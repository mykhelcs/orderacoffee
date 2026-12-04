import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orderacoffee/backend/services/cloudinary_service.dart';
import 'package:orderacoffee/core/errors/failures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CloudinaryService', () {
    test('uploads image with unsigned preset and returns secure_url', () async {
      late Uri capturedUri;
      String? capturedBodyFields;
      final client = MockClient.streaming((request, bodyStream) async {
        capturedUri = request.url;
        final bytes = await bodyStream.toBytes();
        capturedBodyFields = utf8.decode(bytes, allowMalformed: true);
        return http.StreamedResponse(
          Stream.fromIterable([
            utf8.encode(
              jsonEncode({
                'secure_url':
                    'https://res.cloudinary.com/demo/image/upload/v1/cafego/menu_latte.jpg',
                'public_id': 'cafego/menu_latte',
              }),
            ),
          ]),
          200,
        );
      });

      final service = CloudinaryService(
        httpClient: client,
        cloudNameOverride: 'demo',
        uploadPresetOverride: 'cafego_unsigned',
        folderOverride: 'cafego',
      );

      final url = await service.uploadImageBytes(
        Uint8List.fromList([1, 2, 3, 4]),
        filename: 'menu_latte.jpg',
        subfolder: 'menu',
      );

      expect(
        capturedUri.toString(),
        'https://api.cloudinary.com/v1_1/demo/image/upload',
      );
      expect(capturedBodyFields, contains('cafego_unsigned'));
      expect(capturedBodyFields, contains('cafego/menu'));
      expect(
        url,
        'https://res.cloudinary.com/demo/image/upload/v1/cafego/menu_latte.jpg',
      );
    });

    test('throws ValidationFailure when Cloudinary returns an error response', () async {
      final client = MockClient.streaming((_, __) async {
        return http.StreamedResponse(
          Stream.fromIterable([
            utf8.encode('{"error":{"message":"Invalid upload preset"}}'),
          ]),
          400,
        );
      });

      final service = CloudinaryService(
        httpClient: client,
        cloudNameOverride: 'demo',
        uploadPresetOverride: 'bad_preset',
      );

      expect(
        () => service.uploadImageBytes(
          Uint8List.fromList([1, 2, 3]),
          filename: 'photo.jpg',
        ),
        throwsA(isA<ValidationFailure>()),
      );
    });

    test('uploadOrFallbackDataUri returns compact Data URI when unconfigured and small', () async {
      final service = CloudinaryService(
        cloudNameOverride: '',
        uploadPresetOverride: '',
      );
      final smallBytes = Uint8List.fromList(List.filled(64, 42));

      final result = await service.uploadOrFallbackDataUri(
        smallBytes,
        filename: 'avatar.jpg',
      );

      expect(result.startsWith('data:image/jpeg;base64,'), isTrue);
    });

    test('uploadOrFallbackDataUri rejects oversized image when Cloudinary is unconfigured', () async {
      final service = CloudinaryService(
        cloudNameOverride: '',
        uploadPresetOverride: '',
      );
      final oversized = Uint8List(CloudinaryService.maxInlineDataUriBytes + 1);

      expect(
        () => service.uploadOrFallbackDataUri(
          oversized,
          filename: 'big.jpg',
        ),
        throwsA(isA<ValidationFailure>()),
      );
    });

    test('CloudinaryConfig.loadPlatformDefaults loads Android BuildConfig values', () async {
      CloudinaryConfig.resetRuntimeDefaultsForTest();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('orderacoffee/cloudinary_config');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getCloudinaryConfig') {
          return {
            'cloudName': 'dtom7mrnv',
            'uploadPreset': 'ORDERACOFFEE',
            'folder': 'cafego',
          };
        }
        return null;
      });

      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        CloudinaryConfig.resetRuntimeDefaultsForTest();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await CloudinaryConfig.loadPlatformDefaults();

      expect(CloudinaryConfig.isConfigured, isTrue);
      expect(CloudinaryConfig.cloudName, 'dtom7mrnv');
      expect(CloudinaryConfig.uploadPreset, 'ORDERACOFFEE');
      expect(CloudinaryConfig.defaultFolder, 'cafego');
    });
  });
}
