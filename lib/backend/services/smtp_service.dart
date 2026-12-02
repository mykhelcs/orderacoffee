import 'package:flutter/foundation.dart';
import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';

import 'smtp_config.dart';

/// Service responsible for delivering 6-digit OTP verification codes and
/// digital receipts directly over SMTP (Android / iOS / Desktop).
class SmtpService {
  SmtpService({
    Future<SendReport> Function(Message message, SmtpServer server)? sendFunction,
    String? username,
    String? password,
    String? senderEmail,
    String? replyToEmail,
    String? host,
    int? port,
    bool? ssl,
  })  : _sendFunction = sendFunction ??
            ((Message message, SmtpServer server) => send(
                  message,
                  server,
                  timeout: const Duration(seconds: 15),
                )),
        _username = (username ?? SmtpConfig.resolvedUsername).trim(),
        _password =
            (password ?? SmtpConfig.resolvedPassword).replaceAll(' ', '').trim(),
        _senderEmail = (senderEmail ?? SmtpConfig.resolvedSenderEmail).trim(),
        _replyToEmail = (replyToEmail ?? SmtpConfig.resolvedReplyToEmail).trim(),
        _host = (host ?? SmtpConfig.resolvedHost).trim(),
        _port = port ?? SmtpConfig.resolvedPort,
        _ssl = ssl ?? SmtpConfig.resolvedSsl;

  final Future<SendReport> Function(Message message, SmtpServer server)
      _sendFunction;
  final String _username;
  final String _password;
  final String _senderEmail;
  final String _replyToEmail;
  final String _host;
  final int _port;
  final bool _ssl;

  String? _lastError;

  /// Human-readable reason for the most recent SMTP failure, if any.
  String? get lastError => _lastError;

  bool get isConfigured => _username.isNotEmpty && _password.isNotEmpty;

  String get _resolvedFromAddress =>
      (_host.contains('gmail') && _username.isNotEmpty)
          ? _username
          : (_senderEmail.isNotEmpty ? _senderEmail : _username);

  String get _effectiveReplyTo {
    if (_replyToEmail.isEmpty) return '';
    // Avoid sending unowned placeholder Reply-To domains through Gmail, which
    // triggers spam/phishing filters and causes silent inbox non-delivery.
    if (_host.contains('gmail') &&
        _replyToEmail.toLowerCase() == 'noreply@cafego.ph') {
      return '';
    }
    return _replyToEmail;
  }

  SmtpServer _resolvePrimarySmtpServer() {
    // Respect explicit SSL port 465 when configured (standard in .env),
    // otherwise use STARTTLS on port 587 (or mailer's gmail helper).
    if (_port == 465 || _ssl) {
      return SmtpServer(
        _host,
        port: _port > 0 ? _port : 465,
        ssl: true,
        username: _username.isNotEmpty ? _username : null,
        password: _password.isNotEmpty ? _password : null,
        allowInsecure: false,
      );
    }

    if (_host.contains('gmail') && _username.isNotEmpty) {
      return gmail(_username, _password);
    }

    return SmtpServer(
      _host,
      port: _port > 0 ? _port : 587,
      ssl: false,
      username: _username.isNotEmpty ? _username : null,
      password: _password.isNotEmpty ? _password : null,
      allowInsecure: false,
    );
  }

  SmtpServer _resolveFallbackSmtpServer(SmtpServer primaryServer) {
    if (primaryServer.port == 465 || primaryServer.ssl) {
      if (_host.contains('gmail') && _username.isNotEmpty) {
        return gmail(_username, _password);
      }
      return SmtpServer(
        _host,
        port: 587,
        ssl: false,
        username: _username.isNotEmpty ? _username : null,
        password: _password.isNotEmpty ? _password : null,
        allowInsecure: false,
      );
    }

    return SmtpServer(
      _host,
      port: 465,
      ssl: true,
      username: _username.isNotEmpty ? _username : null,
      password: _password.isNotEmpty ? _password : null,
      allowInsecure: false,
    );
  }

  Future<bool> _dispatchMessage(Message message, String cleanRecipient) async {
    final primaryServer = _resolvePrimarySmtpServer();
    try {
      await _sendFunction(message, primaryServer);
      _lastError = null;
      debugPrint(
          '[SMTP Success] Email dispatched to $cleanRecipient (port ${primaryServer.port})');
      return true;
    } catch (primaryError) {
      final fallbackServer = _resolveFallbackSmtpServer(primaryServer);
      debugPrint(
          '[SMTP Notice] Primary SMTP port ${primaryServer.port} failed ($primaryError). Retrying via port ${fallbackServer.port}...');
      try {
        await _sendFunction(message, fallbackServer);
        _lastError = null;
        debugPrint(
            '[SMTP Success] Email dispatched to $cleanRecipient via port ${fallbackServer.port}');
        return true;
      } catch (fallbackError) {
        _lastError = _formatSmtpError(fallbackError);
        debugPrint(
            '[SMTP Error] Failed to send email to $cleanRecipient via SMTP: $fallbackError');
        return false;
      }
    }
  }

  String _formatSmtpError(Object error) {
    final raw = error.toString();
    if (raw.contains('535') ||
        raw.toLowerCase().contains('authentication') ||
        raw.toLowerCase().contains('username and password not accepted')) {
      return 'SMTP authentication failed. Please check SMTP_USERNAME and Google App Password in .env.';
    }
    if (raw.toLowerCase().contains('socketexception') ||
        raw.toLowerCase().contains('timed out') ||
        raw.toLowerCase().contains('timeout') ||
        raw.toLowerCase().contains('failed host lookup')) {
      return 'Could not reach SMTP server ($_host). Please check your device internet connection.';
    }
    return 'SMTP delivery failed: $raw';
  }

  String buildOtpSubject(String otpCode) =>
      'Your COUGHFEE Verification Code: $otpCode';

  String buildOtpPlainText(String otpCode) =>
      'Your 6-digit verification code is: $otpCode. It expires in 10 minutes.';

  String buildOtpHtml(String otpCode) => '''
        <div style="font-family: Arial, Helvetica, sans-serif; max-width: 520px; margin: 0 auto; padding: 28px; border: 1px solid #e3e6f0; border-radius: 16px; background-color: #ffffff;">
          <div style="text-align: center; margin-bottom: 20px;">
            <h1 style="color: #2441FF; margin: 0; font-size: 26px; letter-spacing: -0.5px;">COUGHFEE</h1>
            <p style="color: #6A7188; font-size: 13px; margin: 4px 0 0 0;">Mobile Ordering & Specialty Coffee</p>
          </div>
          <hr style="border: none; border-top: 1px solid #f0f2f8; margin: 20px 0;" />
          <h2 style="color: #12182B; font-size: 18px; margin-top: 0;">Verify your account</h2>
          <p style="color: #6A7188; font-size: 14px; line-height: 1.5;">
            Thank you for creating an account with COUGHFEE. Please use the 6-digit verification code below to verify your email address:
          </p>
          <div style="margin: 24px 0; text-align: center;">
            <div style="display: inline-block; background-color: #F4F5FA; border: 1px solid #E3E6F0; border-radius: 12px; padding: 18px 36px; font-size: 34px; font-weight: 800; letter-spacing: 8px; color: #2441FF;">
              $otpCode
            </div>
          </div>
          <p style="color: #98A0BA; font-size: 12px; line-height: 1.5; margin-bottom: 0;">
            This code will expire in <strong>10 minutes</strong>. If you did not request this verification, you can safely ignore this email.
          </p>
        </div>
      ''';

  Message _buildMessage({
    required String recipientEmail,
    required String subject,
    required String plainTextBody,
    required String htmlBody,
  }) {
    final senderName = SmtpConfig.resolvedSenderName;
    final message = Message()
      ..from = Address(_resolvedFromAddress, senderName)
      ..recipients.add(recipientEmail)
      ..subject = subject
      ..text = plainTextBody
      ..html = htmlBody;

    final replyTo = _effectiveReplyTo;
    if (replyTo.isNotEmpty) {
      message.headers['Reply-To'] = Address(replyTo, senderName);
    }
    return message;
  }

  /// Sends a 6-digit OTP code to [recipientEmail] via SMTP.
  Future<bool> sendOtpEmail({
    required String recipientEmail,
    required String otpCode,
  }) async {
    _lastError = null;
    final cleanRecipient = recipientEmail.trim();

    if (cleanRecipient.isEmpty || !cleanRecipient.contains('@')) {
      _lastError = 'Please enter a valid email address.';
      return false;
    }

    if (kIsWeb) {
      _lastError =
          'Direct SMTP sockets are only supported in the mobile/desktop app.';
      return false;
    }

    if (!isConfigured) {
      _lastError =
          'SMTP credentials are not configured. Run the mobile app with --dart-define-from-file=.env (or ensure .env contains SMTP_USERNAME and SMTP_PASSWORD before building Android).';
      debugPrint('[SMTP Note] $_lastError');
      return false;
    }

    final message = _buildMessage(
      recipientEmail: cleanRecipient,
      subject: buildOtpSubject(otpCode),
      plainTextBody: buildOtpPlainText(otpCode),
      htmlBody: buildOtpHtml(otpCode),
    );

    return _dispatchMessage(message, cleanRecipient);
  }

  /// Sends a digital order receipt to [recipientEmail] via Gmail/SMTP.
  Future<bool> sendReceiptEmail({
    required String recipientEmail,
    required String subject,
    required String plainTextBody,
    required String htmlBody,
  }) async {
    _lastError = null;
    final cleanRecipient = recipientEmail.trim();
    if (cleanRecipient.isEmpty || !cleanRecipient.contains('@')) {
      _lastError = 'Please enter a valid recipient email address.';
      return false;
    }

    if (kIsWeb) {
      _lastError =
          'Direct SMTP sockets are only supported in the mobile/desktop app.';
      return false;
    }

    if (!isConfigured) {
      _lastError =
          'SMTP credentials are not configured in .env (SMTP_USERNAME / SMTP_PASSWORD).';
      return false;
    }

    final message = _buildMessage(
      recipientEmail: cleanRecipient,
      subject: subject,
      plainTextBody: plainTextBody,
      htmlBody: htmlBody,
    );

    return _dispatchMessage(message, cleanRecipient);
  }
}
