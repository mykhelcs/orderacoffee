/// SMTP Configuration for sending OTP verification codes.
///
/// Supports injection via `--dart-define-from-file=.env` or `--dart-define`:
///   flutter run --dart-define-from-file=.env
///   flutter run --dart-define=SMTP_USERNAME=you@gmail.com --dart-define=SMTP_PASSWORD=your_app_password
class SmtpConfig {
  SmtpConfig._();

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

  /// The reply-to address if customers click 'Reply'.
  static const String replyToEmail = String.fromEnvironment(
    'SMTP_REPLY_TO',
    defaultValue: 'noreply@cafego.ph',
  );

  /// The display sender name.
  static const String senderName = String.fromEnvironment(
    'SMTP_SENDER_NAME',
    defaultValue: 'COUGHFEE',
  );

  /// Returns true if SMTP credentials have been provided.
  static bool get isConfigured =>
      username.trim().isNotEmpty && cleanPassword.isNotEmpty;

  /// Optional HTTPS webhook URL used to dispatch OTP emails on Web builds
  /// where raw TCP SMTP sockets are unsupported by browsers.
  static const String webOtpWebhookUrl = String.fromEnvironment(
    'OTP_EMAIL_WEBHOOK_URL',
    defaultValue: '',
  );

  /// Optional shared token included in Web OTP webhook payloads.
  static const String webOtpWebhookToken = String.fromEnvironment(
    'OTP_EMAIL_WEBHOOK_TOKEN',
    defaultValue: '',
  );

  /// Returns true if the Web HTTPS OTP relay URL has been configured.
  static bool get isWebRelayConfigured => webOtpWebhookUrl.trim().isNotEmpty;
}
