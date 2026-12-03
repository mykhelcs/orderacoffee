import 'package:flutter_test/flutter_test.dart';
import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/smtp_service.dart';

void main() {
  setUp(() {
    ReceiptEmailService.clearSentHistory();
  });

  const samplePaidOrder = Order(
    id: 'ORD-1001',
    userId: 'u1',
    userName: 'Maria Santos',
    userEmail: 'maria@example.com',
    items: [
      OrderItem(
        itemId: 'latte',
        name: 'Spanish Latte',
        qty: 1,
        unitPrice: 150.0,
      ),
    ],
    total: 150.0,
    type: OrderType.pickup,
    payment: PaymentMethod.stripe,
    paymentStatus: PaymentStatus.paid,
    status: OrderStatus.received,
  );

  group('ReceiptEmailService (Spark-free real delivery)', () {
    test('returns sent=false and does not mark order as sent when SMTP & webhook are unconfigured', () async {
      final unconfiguredSmtp = SmtpService(
        username: '',
        password: '',
      );
      final service = ReceiptEmailService(
        smtpService: unconfiguredSmtp,
        webhookUrlOverride: '',
      );

      final result = await service.sendOrderReceipt(samplePaidOrder);

      expect(result.sent, isFalse);
      expect(result.channel, 'none');
      expect(result.errorMessage, isNotEmpty);
      expect(ReceiptEmailService.sentRecipientFor(samplePaidOrder.id), isNull);
    });

    test('dispatches real receipt email via Gmail SMTP when configured and marks recipient', () async {
      Message? capturedMessage;
      final configuredSmtp = SmtpService(
        username: 'cafego@gmail.com',
        password: 'apppassword123456',
        senderEmail: 'cafego@gmail.com',
        sendFunction: (Message message, SmtpServer server) async {
          capturedMessage = message;
          return SendReport(message, DateTime.now(), DateTime.now(), DateTime.now());
        },
      );
      final service = ReceiptEmailService(
        smtpService: configuredSmtp,
        webhookUrlOverride: '',
      );

      final result = await service.sendOrderReceipt(samplePaidOrder);

      expect(result.sent, isTrue);
      expect(result.channel, 'smtp');
      expect(result.recipientEmail, 'maria@example.com');
      expect(ReceiptEmailService.sentRecipientFor(samplePaidOrder.id), 'maria@example.com');
      expect(capturedMessage, isNotNull);
      expect(capturedMessage!.recipients, contains('maria@example.com'));
      expect(capturedMessage!.subject, contains('CafeGO Official Receipt'));
      expect(capturedMessage!.html, contains('Spanish Latte'));
    });

    test('returns sent=false when SMTP throws instead of faking success', () async {
      final failingSmtp = SmtpService(
        username: 'cafego@gmail.com',
        password: 'apppassword123456',
        sendFunction: (Message message, SmtpServer server) async {
          throw Exception('SMTP auth failed');
        },
      );
      final service = ReceiptEmailService(
        smtpService: failingSmtp,
        webhookUrlOverride: '',
      );

      final result = await service.sendOrderReceipt(samplePaidOrder);

      expect(result.sent, isFalse);
      expect(ReceiptEmailService.sentRecipientFor(samplePaidOrder.id), isNull);
    });

    test('blocks sending receipt when order paymentStatus is not paid', () async {
      bool sendCalled = false;
      final configuredSmtp = SmtpService(
        username: 'cafego@gmail.com',
        password: 'apppassword123456',
        senderEmail: 'cafego@gmail.com',
        sendFunction: (Message message, SmtpServer server) async {
          sendCalled = true;
          return SendReport(message, DateTime.now(), DateTime.now(), DateTime.now());
        },
      );
      final service = ReceiptEmailService(
        smtpService: configuredSmtp,
        webhookUrlOverride: '',
      );

      final pendingOrder = samplePaidOrder.copyWith(
        id: 'ORD-PENDING-1',
        paymentStatus: PaymentStatus.pending,
      );
      final result = await service.sendOrderReceipt(pendingOrder);

      expect(result.sent, isFalse);
      expect(result.channel, 'none');
      expect(result.errorMessage, contains('confirmed'));
      expect(sendCalled, isFalse);
      expect(ReceiptEmailService.sentRecipientFor('ORD-PENDING-1'), isNull);
    });
  });
}
