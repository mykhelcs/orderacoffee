import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';

import 'smtp_config.dart';

/// Service responsible for delivering 6-digit OTP verification codes via SMTP
/// (Android/Desktop) or an HTTPS email relay webhook (Web).
class SmtpService {
  SmtpService({
    Future<SendReport> Function(Message message, SmtpServer server)? sendFunction,
    String? username,
    String? password,
    String? senderEmail,
    http.Client? httpClient,
    String? webOtpWebhookUrl,
    String? webOtpWebhookToken,
    @visibleForTesting bool? isWebOverride,
  })  : _sendFunction = sendFunction ?? send,
        _username = (username ?? SmtpConfig.username).trim(),
        _password = (password ?? SmtpConfig.cleanPassword).replaceAll(' ', '').trim(),
        _senderEmail = (senderEmail ?? SmtpConfig.senderEmail).trim(),
        _httpClient = httpClient ?? http.Client(),
        _webOtpWebhookUrl = (webOtpWebhookUrl ?? SmtpConfig.webOtpWebhookUrl).trim(),
        _webOtpWebhookToken = (webOtpWebhookToken ?? SmtpConfig.webOtpWebhookToken).trim(),
        _isWeb = isWebOverride ?? kIsWeb;

  final Future<SendReport> Function(Message message, SmtpServer server) _sendFunction;
  final String _username;
  final String _password;
  final String _senderEmail;
  final http.Client _httpClient;
  final String _webOtpWebhookUrl;
  final String _webOtpWebhookToken;
  final bool _isWeb;

  bool get isConfigured => _username.isNotEmpty && _password.isNotEmpty;

  String get _resolvedFromAddress =>
      (SmtpConfig.host.contains('gmail') && _username.isNotEmpty)
          ? _username
          : (_senderEmail.isNotEmpty ? _senderEmail : _username);

  Future<bool> _dispatchMessage(Message message, String cleanRecipient) async {
    try {
      final primaryServer = _resolvePrimarySmtpServer();
      await _sendFunction(message, primaryServer);
      debugPrint(
          '[SMTP Success] Email dispatched to $cleanRecipient (port ${primaryServer.port})');
      return true;
    } catch (primaryError) {
      debugPrint(
          '[SMTP Notice] Primary SMTP port failed ($primaryError). Retrying via explicit SSL port 465...');
      try {
        final fallbackServer = _resolveFallbackSslServer();
        await _sendFunction(message, fallbackServer);
        debugPrint(
            '[SMTP Success] Email dispatched to $cleanRecipient via SSL port 465');
        return true;
      } catch (fallbackError) {
        debugPrint(
            '[SMTP Error] Failed to send email to $cleanRecipient via SMTP: $fallbackError');
        return false;
      }
    }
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

  SmtpServer _resolvePrimarySmtpServer() {
    if (SmtpConfig.host.contains('gmail') && _username.isNotEmpty) {
      return gmail(_username, _password);
    }

    return SmtpServer(
      SmtpConfig.host,
      port: SmtpConfig.port,
      ssl: SmtpConfig.ssl,
      username: _username.isNotEmpty ? _username : null,
      password: _password.isNotEmpty ? _password : null,
      allowInsecure: false,
    );
  }

  SmtpServer _resolveFallbackSslServer() {
    return SmtpServer(
      SmtpConfig.host,
      port: 465,
      ssl: true,
      username: _username.isNotEmpty ? _username : null,
      password: _password.isNotEmpty ? _password : null,
      allowInsecure: false,
    );
  }

  Future<bool> _sendViaWebWebhook({
    required String recipientEmail,
    required String otpCode,
  }) async {
    if (_webOtpWebhookUrl.isEmpty) {
      debugPrint(
        '[COUGHFEE Web Notice] OTP_EMAIL_WEBHOOK_URL is not configured. '
        'Browser builds cannot open raw SMTP TCP sockets directly.',
      );
      return false;
    }

    final uri = Uri.tryParse(_webOtpWebhookUrl);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      debugPrint('[Web Relay Error] Invalid OTP_EMAIL_WEBHOOK_URL: $_webOtpWebhookUrl');
      return false;
    }

    final isGoogleAppsScript = uri.host.endsWith('script.google.com') ||
        uri.host.endsWith('script.googleusercontent.com');

    final payload = <String, dynamic>{
      'to': recipientEmail,
      'subject': buildOtpSubject(otpCode),
      'text': buildOtpPlainText(otpCode),
      'html': buildOtpHtml(otpCode),
      'otpCode': otpCode,
      'senderName': SmtpConfig.senderName,
      if (SmtpConfig.replyToEmail.isNotEmpty) 'replyTo': SmtpConfig.replyToEmail,
      if (_webOtpWebhookToken.isNotEmpty) 'token': _webOtpWebhookToken,
    };

    try {
      final response = await _httpClient
          .post(
            uri,
            headers: <String, String>{
              // Google Apps Script Web Apps reject CORS preflight (OPTIONS) for
              // application/json; text/plain sends a CORS simple request instead.
              'Content-Type': isGoogleAppsScript
                  ? 'text/plain; charset=utf-8'
                  : 'application/json',
            },
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));

      if (response.statusCode < 200 || response.statusCode >= 300) {
        debugPrint(
          '[Web Relay Error] Webhook returned HTTP ${response.statusCode}: ${response.body}',
        );
        return false;
      }

      final trimmedBody = response.body.trim();
      if (trimmedBody.isNotEmpty) {
        try {
          final decoded = jsonDecode(trimmedBody);
          if (decoded is Map<String, dynamic> && decoded['ok'] == false) {
            debugPrint(
              '[Web Relay Error] Webhook reported failure: ${decoded['error'] ?? trimmedBody}',
            );
            return false;
          }
        } catch (_) {
          // Non-JSON 2xx responses from generic webhooks are treated as success.
        }
      }

      debugPrint('[Web Relay Success] Verification email dispatched to $recipientEmail');
      return true;
    } catch (e) {
      debugPrint('[Web Relay Error] Failed to send email to $recipientEmail: $e');
      return false;
    }
  }

  /// Sends a 6-digit OTP code to [recipientEmail] via SMTP (mobile/desktop) or
  /// via the configured HTTPS relay webhook (web).
  Future<bool> sendOtpEmail({
    required String recipientEmail,
    required String otpCode,
  }) async {
    final cleanRecipient = recipientEmail.trim();

    if (_isWeb) {
      return _sendViaWebWebhook(
        recipientEmail: cleanRecipient,
        otpCode: otpCode,
      );
    }

    if (!isConfigured) {
      debugPrint(
        '[SMTP Note] SMTP credentials not configured (check your .env file or --dart-define-from-file=.env). '
        'Email to $cleanRecipient will not be dispatched over network until credentials are provided.',
      );
      return false;
    }

    final fromAddress = _resolvedFromAddress;

    final message = Message()
      ..from = Address(fromAddress, SmtpConfig.senderName)
      ..recipients.add(cleanRecipient)
      ..subject = buildOtpSubject(otpCode)
      ..text = buildOtpPlainText(otpCode);

    if (SmtpConfig.replyToEmail.isNotEmpty) {
      message.headers['Reply-To'] = const Address(SmtpConfig.replyToEmail, SmtpConfig.senderName);
    }

    message.html = buildOtpHtml(otpCode);

    return _dispatchMessage(message, cleanRecipient);
  }

  /// Sends a digital order receipt to [recipientEmail] via free Gmail/SMTP.
  Future<bool> sendReceiptEmail({
    required String recipientEmail,
    required String subject,
    required String plainTextBody,
    required String htmlBody,
  }) async {
    final cleanRecipient = recipientEmail.trim();
    if (cleanRecipient.isEmpty || !cleanRecipient.contains('@')) {
      return false;
    }

    if (kIsWeb || !isConfigured) {
      return false;
    }

    final message = Message()
      ..from = Address(_resolvedFromAddress, SmtpConfig.senderName)
      ..recipients.add(cleanRecipient)
      ..subject = subject
      ..text = plainTextBody
      ..html = htmlBody;

    if (SmtpConfig.replyToEmail.isNotEmpty) {
      message.headers['Reply-To'] =
          const Address(SmtpConfig.replyToEmail, SmtpConfig.senderName);
    }

    return _dispatchMessage(message, cleanRecipient);
  }
}
