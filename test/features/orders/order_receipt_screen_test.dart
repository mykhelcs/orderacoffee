import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/frontend/features/orders/order_receipt_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';

void main() {
  setUp(() {
    ReceiptEmailService.clearSentHistory();
  });

  Order buildOrder({
    required PaymentStatus paymentStatus,
    String? receiptSentTo,
    String? receiptEmailStatus,
    DateTime? receiptSentAt,
  }) {
    return Order(
      id: 'ord-receipt-1',
      userId: 'cust-1',
      userName: 'Anna Reyes',
      userEmail: 'anna@example.com',
      items: const [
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
      paymentStatus: paymentStatus,
      status: OrderStatus.received,
      receiptSentTo: receiptSentTo,
      receiptEmailStatus: receiptEmailStatus,
      receiptSentAt: receiptSentAt,
      createdAt: DateTime(2026, 11, 30, 10, 0),
    );
  }

  testWidgets(
      'unpaid PENDING PAYMENT order never displays "Receipt emailed to" and blocks Email Receipt',
      (tester) async {
    final pendingOrder = buildOrder(paymentStatus: PaymentStatus.pending);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          singleOrderStreamProvider('ord-receipt-1')
              .overrideWith((_) => Stream.value(pendingOrder)),
        ],
        child: const MaterialApp(
          home: OrderReceiptScreen(orderId: 'ord-receipt-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('PENDING PAYMENT'), findsOneWidget);
    expect(find.textContaining('Receipt emailed to'), findsNothing);
    expect(find.textContaining('Payment pending'), findsOneWidget);
    expect(find.text('Complete Payment to Email Receipt'), findsOneWidget);
  });

  testWidgets(
      'paid but un-emailed order shows "Receipt not emailed yet" and active Email Receipt button',
      (tester) async {
    final paidUnsent = buildOrder(paymentStatus: PaymentStatus.paid);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          singleOrderStreamProvider('ord-receipt-1')
              .overrideWith((_) => Stream.value(paidUnsent)),
        ],
        child: const MaterialApp(
          home: OrderReceiptScreen(orderId: 'ord-receipt-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Receipt emailed to'), findsNothing);
    expect(find.textContaining('Receipt not emailed yet'), findsOneWidget);
    expect(find.text('Email Receipt'), findsOneWidget);
  });

  testWidgets(
      'paid and verified-emailed order shows green emailed banner with recipient',
      (tester) async {
    final paidSent = buildOrder(
      paymentStatus: PaymentStatus.paid,
      receiptSentTo: 'anna@example.com',
      receiptEmailStatus: 'sent',
      receiptSentAt: DateTime(2026, 11, 30, 10, 5),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          singleOrderStreamProvider('ord-receipt-1')
              .overrideWith((_) => Stream.value(paidSent)),
        ],
        child: const MaterialApp(
          home: OrderReceiptScreen(orderId: 'ord-receipt-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Receipt emailed to anna@example.com'),
        findsOneWidget);
    expect(find.text('Resend Email Receipt'), findsOneWidget);
  });
}
