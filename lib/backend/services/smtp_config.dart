import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// SMTP Configuration for sending 6-digit OTP verification codes and receipts.
///
/// Reads compile-time values from `--dart-define-from-file=.env` (or
/// `--dart-define`), and on Android also falls back to values loaded from the
/// local `.env` into Android `BuildConfig` at build time so `flutter run` and
/// Android Studio runs work out of the box.
class SmtpConfig {
  SmtpConfig._();

  static const MethodChannel _channel = MethodChannel('orderacoffee/smtp_config');

  static const String host = String.fromEnvironment(
    'SMTP_HOST',
    defaultValue: 'smtp.gmail.com',
  );
  static const int port = int.fromEnvironment(
    'SMTP_PORT',
    defaultValue: 465,
  );
  static const bool ssl = bool.fromEnvironment(
    'SMTP_SSL',
    defaultValue: true,
  );

  /// Your SMTP username / email address (injected via --dart-define-from-file=.env).
  static const String username = String.fromEnvironment(
    'SMTP_USERNAME',
    defaultValue: '',
  );

  /// Your SMTP password or Google App Password (injected via --dart-define-from-file=.env).
  static const String password = String.fromEnvironment(
    'SMTP_PASSWORD',
    defaultValue: '',
  );

  /// Sanitized password with any spaces removed (Google App Passwords are 16 chars).
  static String get cleanPassword => password.replaceAll(' ', '').trim();

  /// The from email shown in the recipient's inbox.
  static const String senderEmail = String.fromEnvironment(
    'SMTP_SENDER_EMAIL',
    defaultValue: '',
  );

  /// Optional reply-to address if customers click 'Reply'.
  static const String replyToEmail = String.fromEnvironment(
    'SMTP_REPLY_TO',
    defaultValue: '',
  );

  /// The display sender name.
  static const String senderName = String.fromEnvironment(
    'SMTP_SENDER_NAME',
    defaultValue: 'COUGHFEE',
  );

  /// Returns true if compile-time SMTP credentials have been provided.
  static bool get isConfigured =>
      username.trim().isNotEmpty && cleanPassword.isNotEmpty;

  // ─── Runtime Platform Fallback (Android BuildConfig from local .env) ─────

  static String? _runtimeHost;
  static int? _runtimePort;
  static bool? _runtimeSsl;
  static String? _runtimeUsername;
  static String? _runtimePassword;
  static String? _runtimeSenderEmail;
  static String? _runtimeSenderName;

  /// Loads SMTP settings exposed by the Android host when `--dart-define`
  /// credentials were not passed on the command line. Safe no-op on other
  /// platforms or in unit tests.
  static Future<void> loadPlatformDefaults() async {
    if (isConfigured || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('getSmtpConfig');
      if (raw == null) return;
      final hostVal = (raw['host'] as String? ?? '').trim();
      final portVal = int.tryParse('${raw['port'] ?? ''}');
      final sslRaw = raw['ssl'];
      final sslVal = sslRaw is bool
          ? sslRaw
          : '${sslRaw ?? ''}'.trim().toLowerCase() == 'true';
      final userVal = (raw['username'] as String? ?? '').trim();
      final passVal = (raw['password'] as String? ?? '').replaceAll(' ', '').trim();
      final senderVal = (raw['senderEmail'] as String? ?? '').trim();
      final nameVal = (raw['senderName'] as String? ?? '').trim();

      if (hostVal.isNotEmpty) _runtimeHost = hostVal;
      if (portVal != null && portVal > 0) _runtimePort = portVal;
      if (sslRaw != null) _runtimeSsl = sslVal;
      if (userVal.isNotEmpty) _runtimeUsername = userVal;
      if (passVal.isNotEmpty) _runtimePassword = passVal;
      if (senderVal.isNotEmpty) _runtimeSenderEmail = senderVal;
      if (nameVal.isNotEmpty) _runtimeSenderName = nameVal;
    } catch (_) {
      // Safe no-op in widget/unit tests or unsupported hosts.
    }
  }

  @visibleForTesting
  static void resetRuntimeDefaultsForTest() {
    _runtimeHost = null;
    _runtimePort = null;
    _runtimeSsl = null;
    _runtimeUsername = null;
    _runtimePassword = null;
    _runtimeSenderEmail = null;
    _runtimeSenderName = null;
  }

  static String get resolvedHost =>
      host.trim().isNotEmpty ? host.trim() : (_runtimeHost ?? 'smtp.gmail.com');

  static int get resolvedPort {
    if (username.trim().isNotEmpty) return port;
    return _runtimePort ?? port;
  }

  static bool get resolvedSsl {
    if (username.trim().isNotEmpty) return ssl;
    return _runtimeSsl ?? ssl;
  }

  static String get resolvedUsername =>
      username.trim().isNotEmpty ? username.trim() : (_runtimeUsername ?? '');

  static String get resolvedPassword =>
      cleanPassword.isNotEmpty ? cleanPassword : (_runtimePassword ?? '');

  static String get resolvedSenderEmail => senderEmail.trim().isNotEmpty
      ? senderEmail.trim()
      : (_runtimeSenderEmail ?? '');

  static String get resolvedSenderName => senderName.trim().isNotEmpty
      ? senderName.trim()
      : (_runtimeSenderName ?? 'COUGHFEE');

  static String get resolvedReplyToEmail => replyToEmail.trim();

  static bool get resolvedIsConfigured =>
      resolvedUsername.isNotEmpty && resolvedPassword.isNotEmpty;
}
