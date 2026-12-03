import 'dart:convert';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';

void main() {
  group('Stripe Test Mode Card Checkout & Real Refund API', () {
    setUp(() {
      StripeConfig.clearRuntimeKeys();
      NotificationRepository.clearLocalNotificationsForTesting();
    });

    tearDown(() {
      StripeConfig.clearRuntimeKeys();
    });

    test('StripeService.createRefund calls /v1/refunds with Bearer secret key and maps response', () async {
      await StripeConfig.setRuntimeSecretKey('sk_test_fake_123456');
      String? authHeader;
      String? bodyCaptured;

      final mockHttp = MockClient((req) async {
        authHeader = req.headers['Authorization'];
        bodyCaptured = req.body;
        return http.Response(
          jsonEncode({
            'id': 're_3real_refund_01',
            'status': 'succeeded',
            'amount': 19000,
          }),
          200,
        );
      });

      final stripe = StripeService(httpClient: mockHttp);
      final res = await stripe.createRefund(
        orderId: 'ord_real_1',
        paymentIntentId: 'pi_3real_intent_01',
        amountCentavos: 19000,
      );

      expect(res.succeeded, isTrue);
      expect(res.isSimulated, isFalse);
      expect(res.refundId, 're_3real_refund_01');
      expect(authHeader, 'Bearer sk_test_fake_123456');
      expect(bodyCaptured, contains('payment_intent=pi_3real_intent_01'));
      expect(bodyCaptured, contains('amount=19000'));
    });

    test('OrdersNotifier routes PaymentMethod.card through Stripe and executes real refund on cancel', () async {
      await StripeConfig.setRuntimeSecretKey('sk_test_fake_123456');
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final notifRepo = NotificationRepository(firestore: fakeFs);
      var calledRefundApi = false;

      final mockHttp = MockClient((req) async {
        if (req.url.path.endsWith('/payment_intents')) {
          return http.Response(
            jsonEncode({
              'id': 'pi_3real_card_99',
              'client_secret': 'pi_3real_card_99_secret_xyz',
              'amount': 19000,
              'currency': 'php',
              'status': 'requires_payment_method',
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/refunds')) {
          calledRefundApi = true;
          return http.Response(
            jsonEncode({
              'id': 're_3real_refund_99',
              'status': 'succeeded',
              'amount': 19000,
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });

      final notifier = OrdersNotifier(
        orderRepo,
        PayMongoService(),
        null,
        ReceiptEmailService(),
        StripeService(httpClient: mockHttp),
        true,
        notifRepo,
      );

      final orderId = await notifier.placeOrder(const OrderDraft(
        userId: 'cust_stripe_real',
        userName: 'Marco Santos',
        items: [OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 190)],
        type: OrderType.dineIn,
        tableNo: 'Table 2',
        payment: PaymentMethod.card,
      ));

      expect(notifier.state.lastStripeIntent?.id, 'pi_3real_card_99');

      await notifier.completeStripePayment(
        orderId,
        paymentIntentId: 'pi_3real_card_99',
      );

      final cancelRes = await notifier.cancelOrderWithReason(
        orderId,
        cancelReason: 'Customer changed order',
        asStaff: true,
        cancelledBy: 'staff_1',
        cancelledByRole: 'staff',
      );

      expect(calledRefundApi, isTrue);
      expect(cancelRes.refundProcessed, isTrue);
      expect(cancelRes.order.refundId, 're_3real_refund_99');
      expect(cancelRes.order.paymentStatus, PaymentStatus.refunded);
      expect(cancelRes.order.refundStatus, RefundStatus.refunded);
    });
  });
}
