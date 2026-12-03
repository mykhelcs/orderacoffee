import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/smtp_service.dart';
import 'package:orderacoffee/core/url_opener.dart';

class ReceiptEmailResult {
  const ReceiptEmailResult({
    required this.sent,
    required this.recipientEmail,
    required this.subject,
    required this.plainTextBody,
    required this.htmlBody,
    required this.channel,
    this.errorMessage,
  });

  final bool sent;
  final String recipientEmail;
  final String subject;
  final String plainTextBody;
  final String htmlBody;
  final String channel;
  final String? errorMessage;
}

/// Formats and delivers digital order receipts via free Gmail SMTP (`mailer` /
/// [SmtpService]), an optional free HTTP webhook, or `mailto:` fallback on Web.
class ReceiptEmailService {
  ReceiptEmailService({
    http.Client? httpClient,
    SmtpService? smtpService,
    String? webhookUrlOverride,
  })  : _httpClient = httpClient ?? http.Client(),
        _smtpService = smtpService ?? SmtpService(),
        _webhookUrlOverride = webhookUrlOverride;

  final http.Client _httpClient;
  final SmtpService _smtpService;
  final String? _webhookUrlOverride;

  static const String webhookUrl = String.fromEnvironment(
    'RECEIPT_EMAIL_WEBHOOK_URL',
    defaultValue: '',
  );

  static final Map<String, String> _sentReceiptsByOrderId = {};

  static String? sentRecipientFor(String orderId) =>
      _sentReceiptsByOrderId[orderId];

  static void recordSentRecipient(String orderId, String email) {
    final clean = email.trim();
    if (orderId.isNotEmpty && clean.isNotEmpty) {
      _sentReceiptsByOrderId[orderId] = clean;
    }
  }

  static void clearSentHistory() => _sentReceiptsByOrderId.clear();

  String buildSubject(Order order) {
    final badge = order.paymentStatus == PaymentStatus.paid
        ? 'PAID'
        : order.payment.label;
    return 'CafeGO Official Receipt • Order #${order.id} ($badge)';
  }

  String _fulfillmentSummary(Order order) {
    switch (order.type) {
      case OrderType.dineIn:
        final serveware =
            (order.serveware != null && order.serveware!.isNotEmpty)
                ? ' (${order.serveware})'
                : '';
        return 'Dine-In • ${order.tableNo ?? 'Open Seating'}$serveware';
      case OrderType.pickup:
        return 'Pickup • ${order.pickupTime ?? 'ASAP'}';
      case OrderType.delivery:
        return 'Delivery • ${order.address ?? 'Cebu City'}';
    }
  }

  String _formattedDate(Order order) {
    final dt = order.createdAt ?? DateTime.now();
    return DateFormat('MMM dd, yyyy • hh:mm a').format(dt);
  }

  String buildPlainTextReceipt(Order order) {
    final buf = StringBuffer();
    final subtotal = order.computedSubtotal;
    final payRef = order.stripePaymentId ??
        order.stripePaymentIntentId ??
        order.paymongoPaymentId ??
        order.paymongoCheckoutId ??
        '';

    buf.writeln('CafeGO Cebu — Digital Official Receipt');
    buf.writeln('======================================');
    buf.writeln('Order ID: #${order.id}');
    buf.writeln('Date: ${_formattedDate(order)}');
    buf.writeln('Customer: ${order.userName}');
    if ((order.userEmail ?? '').trim().isNotEmpty) {
      buf.writeln('Email: ${order.userEmail!.trim()}');
    }
    buf.writeln('Branch: ${order.branchName ?? 'CafeGO Cebu'}');
    buf.writeln('Service: ${_fulfillmentSummary(order)}');
    buf.writeln('');
    buf.writeln('Items:');
    for (final item in order.items) {
      final custom = item.customizationSummary.isNotEmpty
          ? ' (${item.customizationSummary})'
          : '';
      buf.writeln(
        ' - ${item.qty}x ${item.name}$custom: PHP ${item.total.toStringAsFixed(2)}',
      );
    }
    buf.writeln('--------------------------------------');
    buf.writeln('Subtotal: PHP ${subtotal.toStringAsFixed(2)}');
    if (order.deliveryFee > 0) {
      buf.writeln('Delivery Fee: PHP ${order.deliveryFee.toStringAsFixed(2)}');
    }
    if (order.discount > 0) {
      buf.writeln(
        'Loyalty Discount: -PHP ${order.discount.toStringAsFixed(2)}',
      );
    }
    buf.writeln('TOTAL: PHP ${order.total.toStringAsFixed(2)}');
    buf.writeln('');
    buf.writeln('Payment Method: ${order.payment.label}');
    buf.writeln(
      'Payment Status: ${order.paymentStatus.value.toUpperCase()}',
    );
    if (payRef.isNotEmpty) {
      buf.writeln('Payment Reference: $payRef');
    }
    buf.writeln('');
    buf.writeln('Thank you for brewing with CafeGO Cebu!');
    return buf.toString();
  }

  static String _escapeHtml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&#39;');
  }

  String buildHtmlReceipt(Order order) {
    final subtotal = order.computedSubtotal;
    final payRef = order.stripePaymentId ??
        order.stripePaymentIntentId ??
        order.paymongoPaymentId ??
        order.paymongoCheckoutId ??
        '';
    final isPaid = order.paymentStatus == PaymentStatus.paid;

    final itemRows = order.items.map((item) {
      final custom = item.customizationSummary.isNotEmpty
          ? '<div style="font-size:12px;color:#6E5A4F;">${_escapeHtml(item.customizationSummary)}</div>'
          : '';
      return '''
<tr>
  <td style="padding:8px 0;border-bottom:1px solid #EFE7E0;">
    <strong>${item.qty}x ${_escapeHtml(item.name)}</strong>
    $custom
  </td>
  <td style="padding:8px 0;border-bottom:1px solid #EFE7E0;text-align:right;white-space:nowrap;">
    &#8369;${item.total.toStringAsFixed(2)}
  </td>
</tr>''';
    }).join();

    return '''
<div style="font-family:Arial,Helvetica,sans-serif;max-width:560px;margin:0 auto;color:#2E221D;background:#FAF7F2;padding:20px;border-radius:12px;border:1px solid #E5DDD8;">
  <h2 style="margin:0 0 6px 0;color:#2E221D;">CafeGO Official Receipt</h2>
  <p style="margin:0 0 14px 0;font-size:13px;color:#6E5A4F;">Order #${_escapeHtml(order.id)} &bull; ${_escapeHtml(_formattedDate(order))}</p>
  <div style="background:#FFFFFF;padding:14px;border-radius:10px;border:1px solid #EFE7E0;margin-bottom:14px;">
    <p style="margin:0 0 4px 0;font-size:13px;"><strong>Customer:</strong> ${_escapeHtml(order.userName)}</p>
    <p style="margin:0 0 4px 0;font-size:13px;"><strong>Branch:</strong> ${_escapeHtml(order.branchName ?? 'CafeGO Cebu')}</p>
    <p style="margin:0;font-size:13px;"><strong>Service:</strong> ${_escapeHtml(_fulfillmentSummary(order))}</p>
  </div>
  <table style="width:100%;border-collapse:collapse;font-size:14px;background:#FFFFFF;padding:12px;border-radius:10px;">
    $itemRows
    <tr>
      <td style="padding:8px 0;">Subtotal</td>
      <td style="padding:8px 0;text-align:right;">&#8369;${subtotal.toStringAsFixed(2)}</td>
    </tr>
    ${order.deliveryFee > 0 ? '<tr><td style="padding:4px 0;">Delivery Fee</td><td style="padding:4px 0;text-align:right;">&#8369;${order.deliveryFee.toStringAsFixed(2)}</td></tr>' : ''}
    ${order.discount > 0 ? '<tr><td style="padding:4px 0;">Loyalty Discount</td><td style="padding:4px 0;text-align:right;">-&#8369;${order.discount.toStringAsFixed(2)}</td></tr>' : ''}
    <tr>
      <td style="padding:10px 0 4px 0;font-weight:700;font-size:16px;border-top:2px solid #2E221D;">Total</td>
      <td style="padding:10px 0 4px 0;font-weight:700;font-size:16px;text-align:right;border-top:2px solid #2E221D;">&#8369;${order.total.toStringAsFixed(2)}</td>
    </tr>
  </table>
  <p style="margin:14px 0 4px 0;font-size:13px;">
    <strong>Payment:</strong> ${_escapeHtml(order.payment.label)} &bull;
    <strong style="color:${isPaid ? '#2E7D32' : '#B26A00'};">${_escapeHtml(order.paymentStatus.value.toUpperCase())}</strong>
  </p>
  ${payRef.isNotEmpty ? '<p style="margin:0 0 8px 0;font-size:12px;color:#6E5A4F;">Payment Ref: ${_escapeHtml(payRef)}</p>' : ''}
  <p style="margin:12px 0 0 0;font-size:12px;color:#6E5A4F;">Thank you for ordering with CafeGO Cebu!</p>
</div>''';
  }

  String buildMailtoUrl(Order order, {String? recipientEmail}) {
    final email = (recipientEmail ?? order.userEmail ?? '').trim();
    return Uri(
      scheme: 'mailto',
      path: email,
      queryParameters: {
        'subject': buildSubject(order),
        'body': buildPlainTextReceipt(order),
      },
    ).toString();
  }

  Future<ReceiptEmailResult> sendOrderReceipt(
    Order order, {
    String? overrideEmail,
    bool openMailClientFallback = false,
  }) async {
    final email = (overrideEmail ?? order.userEmail ?? '').trim();
    final subject = buildSubject(order);
    final plainTextBody = buildPlainTextReceipt(order);
    final htmlBody = buildHtmlReceipt(order);

    if (order.paymentStatus != PaymentStatus.paid) {
      return ReceiptEmailResult(
        sent: false,
        recipientEmail: email,
        subject: subject,
        plainTextBody: plainTextBody,
        htmlBody: htmlBody,
        channel: 'none',
        errorMessage:
            'Receipt cannot be emailed until payment is confirmed.',
      );
    }

    if (email.isEmpty || !email.contains('@')) {
      return ReceiptEmailResult(
        sent: false,
        recipientEmail: email,
        subject: subject,
        plainTextBody: plainTextBody,
        htmlBody: htmlBody,
        channel: 'none',
        errorMessage: 'Please enter a valid recipient email address.',
      );
    }

    var channel = 'none';
    var delivered = false;

    final effectiveWebhook = (_webhookUrlOverride ?? webhookUrl).trim();
    if (effectiveWebhook.isNotEmpty) {
      try {
        final response = await _httpClient
            .post(
              Uri.parse(effectiveWebhook),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({
                'to': email,
                'customerName': order.userName,
                'subject': subject,
                'text': plainTextBody,
                'html': htmlBody,
                'orderId': order.id,
                'total': order.total,
                'paymentMethod': order.payment.value,
                'paymentStatus': order.paymentStatus.value,
              }),
            )
            .timeout(const Duration(seconds: 8));
        if (response.statusCode >= 200 && response.statusCode < 300) {
          channel = 'webhook';
          delivered = true;
        }
      } catch (_) {}
    }

    if (!delivered && !kIsWeb) {
      final smtpSent = await _smtpService.sendReceiptEmail(
        recipientEmail: email,
        subject: subject,
        plainTextBody: plainTextBody,
        htmlBody: htmlBody,
      );
      if (smtpSent) {
        channel = 'smtp';
        delivered = true;
      }
    }

    if (!delivered && (openMailClientFallback || kIsWeb)) {
      if (openMailClientFallback) {
        final launched = await openExternalUrl(
          buildMailtoUrl(order, recipientEmail: email),
          newTab: false,
        );
        if (launched) {
          channel = 'mailto';
          delivered = true;
        }
      }
    }

    if (delivered) {
      _sentReceiptsByOrderId[order.id] = email;
      return ReceiptEmailResult(
        sent: true,
        recipientEmail: email,
        subject: subject,
        plainTextBody: plainTextBody,
        htmlBody: htmlBody,
        channel: channel,
      );
    }

    final failureReason = kIsWeb
        ? 'Direct SMTP cannot run in a browser. Choose "Open in Mail App" to send via your mail client.'
        : (_smtpService.lastError ??
            (_smtpService.isConfigured
                ? 'Failed to deliver email via SMTP. Please check your internet connection and try again.'
                : 'SMTP credentials are not configured in .env (SMTP_USERNAME / SMTP_PASSWORD). Use "Open in Mail App" or configure Gmail SMTP.'));

    return ReceiptEmailResult(
      sent: false,
      recipientEmail: email,
      subject: subject,
      plainTextBody: plainTextBody,
      htmlBody: htmlBody,
      channel: 'none',
      errorMessage: failureReason,
    );
  }
}
