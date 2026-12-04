import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:orderacoffee/core/errors/failures.dart';

/// Environment configuration for free unsigned Cloudinary uploads.
///
/// Inject via `--dart-define-from-file=.env` or `--dart-define`:
///   CLOUDINARY_CLOUD_NAME=<your_cloud_name>
///   CLOUDINARY_UPLOAD_PRESET=<your_unsigned_preset>
///   CLOUDINARY_FOLDER=cafego
///
/// On Android, also automatically falls back to values loaded from `.env` via
/// `BuildConfig` when `--dart-define` flags were not passed.
class CloudinaryConfig {
  CloudinaryConfig._();

  static const MethodChannel _channel =
      MethodChannel('orderacoffee/cloudinary_config');

  static const String _compileCloudName = String.fromEnvironment(
    'CLOUDINARY_CLOUD_NAME',
    defaultValue: '',
  );

  static const String _compileUploadPreset = String.fromEnvironment(
    'CLOUDINARY_UPLOAD_PRESET',
    defaultValue: '',
  );

  static const String _compileDefaultFolder = String.fromEnvironment(
    'CLOUDINARY_FOLDER',
    defaultValue: 'cafego',
  );

  static String? _runtimeCloudName;
  static String? _runtimeUploadPreset;
  static String? _runtimeDefaultFolder;

  static String get cloudName =>
      _compileCloudName.trim().isNotEmpty
          ? _compileCloudName.trim()
          : (_runtimeCloudName ?? '').trim();

  static String get uploadPreset =>
      _compileUploadPreset.trim().isNotEmpty
          ? _compileUploadPreset.trim()
          : (_runtimeUploadPreset ?? '').trim();

  static String get defaultFolder {
    final compiled = _compileDefaultFolder.trim();
    if (compiled.isNotEmpty && compiled != 'cafego') return compiled;
    final runtime = (_runtimeDefaultFolder ?? '').trim();
    return runtime.isNotEmpty ? runtime : (compiled.isNotEmpty ? compiled : 'cafego');
  }

  static bool get isConfigured =>
      cloudName.trim().isNotEmpty && uploadPreset.trim().isNotEmpty;

  /// Loads Cloudinary config exposed by the Android host (`BuildConfig`) when
  /// `--dart-define` flags were not supplied. Safe no-op on other platforms.
  static Future<void> loadPlatformDefaults() async {
    if (isConfigured || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('getCloudinaryConfig');
      if (raw == null) return;
      final cloudVal = (raw['cloudName'] as String? ?? '').trim();
      final presetVal = (raw['uploadPreset'] as String? ?? '').trim();
      final folderVal = (raw['folder'] as String? ?? '').trim();
      if (cloudVal.isNotEmpty) _runtimeCloudName = cloudVal;
      if (presetVal.isNotEmpty) _runtimeUploadPreset = presetVal;
      if (folderVal.isNotEmpty) _runtimeDefaultFolder = folderVal;
    } catch (_) {
      // Safe no-op in widget/unit tests or unsupported hosts.
    }
  }

  @visibleForTesting
  static void resetRuntimeDefaultsForTest() {
    _runtimeCloudName = null;
    _runtimeUploadPreset = null;
    _runtimeDefaultFolder = null;
  }
}

/// Spark-plan-compatible image upload client using Cloudinary unsigned upload presets.
///
/// Uses only public `cloud_name` + unsigned `upload_preset` (no API secret is ever
/// bundled in client builds). When unconfigured, small images fall back safely to
/// compact base64 Data URIs without storing raw files in Firebase Storage.
class CloudinaryService {
  CloudinaryService({
    http.Client? httpClient,
    String? cloudNameOverride,
    String? uploadPresetOverride,
    String? folderOverride,
  })  : _httpClient = httpClient ?? http.Client(),
        _cloudNameOverride = cloudNameOverride,
        _uploadPresetOverride = uploadPresetOverride,
        _folderOverride = folderOverride;

  /// Conservative cap (~200 KB raw bytes -> ~270 KB base64) so fallback Data URIs
  /// stay well below Firestore's 1 MiB document size limit.
  static const int maxInlineDataUriBytes = 200 * 1024;

  final http.Client _httpClient;
  final String? _cloudNameOverride;
  final String? _uploadPresetOverride;
  final String? _folderOverride;

  String get _cloudName =>
      (_cloudNameOverride ?? CloudinaryConfig.cloudName).trim();

  String get _uploadPreset =>
      (_uploadPresetOverride ?? CloudinaryConfig.uploadPreset).trim();

  String get _baseFolder {
    final folder = (_folderOverride ?? CloudinaryConfig.defaultFolder).trim();
    return folder.isEmpty ? 'cafego' : folder;
  }

  bool get isConfigured => _cloudName.isNotEmpty && _uploadPreset.isNotEmpty;

  /// Uploads [bytes] to Cloudinary and returns the HTTPS `secure_url`.
  Future<String> uploadImageBytes(
    Uint8List bytes, {
    required String filename,
    String? subfolder,
    String mimeType = 'image/jpeg',
  }) async {
    if (!isConfigured) {
      throw const ValidationFailure(
        'Cloudinary image hosting is not configured (missing CLOUDINARY_CLOUD_NAME / CLOUDINARY_UPLOAD_PRESET).',
      );
    }

    final uri =
        Uri.parse('https://api.cloudinary.com/v1_1/$_cloudName/image/upload');
    final request = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = _uploadPreset;

    final folder = (subfolder != null && subfolder.trim().isNotEmpty)
        ? '$_baseFolder/${subfolder.trim()}'
        : _baseFolder;
    request.fields['folder'] = folder;

    request.files.add(
      http.MultipartFile.fromBytes(
        'file',
        bytes,
        filename: filename,
      ),
    );

    final streamed = await _httpClient.send(request);
    final body = await streamed.stream.bytesToString();

    if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
      String message = 'Cloudinary upload failed (HTTP ${streamed.statusCode})';
      try {
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        final errMsg =
            (decoded['error'] as Map<String, dynamic>?)?['message'] as String?;
        if (errMsg != null && errMsg.trim().isNotEmpty) {
          message = 'Cloudinary upload failed: $errMsg';
        }
      } catch (_) {}
      throw ValidationFailure(message);
    }

    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final secureUrl = (decoded['secure_url'] as String? ?? '').trim();
    if (secureUrl.isEmpty) {
      throw const ValidationFailure(
        'Cloudinary response did not contain a secure_url.',
      );
    }
    return secureUrl;
  }

  /// Uploads via Cloudinary when configured, or returns a bounded Data URI when
  /// offline/unconfigured. Throws [ValidationFailure] if unconfigured and too large.
  Future<String> uploadOrFallbackDataUri(
    Uint8List bytes, {
    required String filename,
    String? subfolder,
    String mimeType = 'image/jpeg',
  }) async {
    if (isConfigured) {
      return uploadImageBytes(
        bytes,
        filename: filename,
        subfolder: subfolder,
        mimeType: mimeType,
      );
    }

    if (bytes.lengthInBytes > maxInlineDataUriBytes) {
      throw const ValidationFailure(
        'Image exceeds 200 KB inline limit. Configure Cloudinary free image hosting or paste an HTTPS image URL.',
      );
    }

    return 'data:$mimeType;base64,${base64Encode(bytes)}';
  }
}
