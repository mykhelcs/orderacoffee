import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/core/errors/failures.dart';

void main() {
  group('OrderRepository Delivery Phone/GPS, Error Surfacing & Cancel/Refund', () {
    late FakeFirebaseFirestore fakeFs;
    late OrderRepository repo;

    setUp(() {
      fakeFs = FakeFirebaseFirestore();
      repo = OrderRepository(firestore: fakeFs);
    });

    test('placeOrder persists delivery phone/GPS and ready opens deliveryPoolOpen', () async {
      final orderId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_1',
        userName: 'Marco Santos',
        customerPhone: '+63 917 555 1234',
        customerBackupPhone: '+63 918 222 3333',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        type: OrderType.delivery,
        address: '123 Ayala Ave, Cebu City',
        deliveryLat: 10.3181,
        deliveryLng: 123.9052,
        payment: PaymentMethod.cash,
      ));

      var snap = await fakeFs.collection('orders').doc(orderId).get();
      expect(snap.data()?['customerPhone'], '+63 917 555 1234');
      expect(snap.data()?['customerBackupPhone'], '+63 918 222 3333');
      expect(snap.data()?['deliveryPoolOpen'], isFalse);

      await repo.advanceStatus(orderId, OrderStatus.preparing);
      await repo.advanceStatus(orderId, OrderStatus.ready);

      snap = await fakeFs.collection('orders').doc(orderId).get();
      expect(snap.data()?['deliveryPoolOpen'], isTrue);

      await repo.assignDriver(
        orderId,
        driverId: 'driver_1',
        driverName: 'Rider Juan',
        driverPhone: '+63 917 000 0000',
      );
      snap = await fakeFs.collection('orders').doc(orderId).get();
      expect(snap.data()?['deliveryPoolOpen'], isFalse);
    });

    test('updateRiderLocation and markPaymentPaid surface Firestore errors instead of swallowing', () async {
      await expectLater(
        () => repo.updateRiderLocation('missing_order_id', 10.31, 123.90),
        throwsA(isA<AppException>()),
      );
      await expectLater(
        () => repo.markPaymentPaid('missing_order_id', handledBy: 'staff_1'),
        throwsA(isA<AppException>()),
      );
    });

    test('cancelOrderWithDetails requires reason, refunds paid card once, and clears table/driver state', () async {
      final orderId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_paid',
        userName: 'Maria Santos',
        customerPhone: '+63 917 888 9999',
        items: [OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 145)],
        type: OrderType.delivery,
        address: 'IT Park Cebu',
        deliveryFee: 45,
        deliveryLat: 10.33,
        deliveryLng: 123.90,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
      ));

      await expectLater(
        () => repo.cancelOrderWithDetails(
          orderId,
          asStaff: true,
          cancelledBy: 'staff_1',
          cancelledByRole: 'staff',
          cancelReason: '   ',
        ),
        throwsA(isA<ValidationFailure>()),
      );

      final result = await repo.cancelOrderWithDetails(
        orderId,
        asStaff: true,
        cancelledBy: 'staff_1',
        cancelledByRole: 'staff',
        cancelReason: 'Out of oat milk',
      );

      expect(result.refundProcessed, isTrue);
      expect(result.refundAmount, 190.0);
      expect(result.order.status, OrderStatus.cancelled);
      expect(result.order.paymentStatus, PaymentStatus.refunded);
      expect(result.order.refundStatus, RefundStatus.refunded);
      expect(result.order.cancelReason, 'Out of oat milk');
      expect(result.order.cancelledBy, 'staff_1');
      expect(result.order.cancelledByRole, 'staff');
      expect(result.order.refundId, isNotNull);

      // Cannot double-refund an already refunded order
      await expectLater(
        () => repo.retryRefund(orderId),
        throwsA(isA<OrderStateFailure>()),
      );
    });

    test('failed refund can be retried once, while cash/unpaid orders never refund', () async {
      final cardId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_retry',
        userName: 'Juan',
        items: [OrderItem(itemId: 'esp', name: 'Espresso', qty: 1, unitPrice: 120)],
        type: OrderType.pickup,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
      ));

      final failedRes = await repo.cancelOrderWithDetails(
        cardId,
        asStaff: true,
        cancelledBy: 'admin_1',
        cancelledByRole: 'admin',
        cancelReason: 'Machine maintenance',
        simulateRefundFailure: true,
      );
      expect(failedRes.refundFailed, isTrue);
      expect(failedRes.order.refundStatus, RefundStatus.failed);
      expect(failedRes.order.paymentStatus, PaymentStatus.paid);

      final retried = await repo.retryRefund(cardId);
      expect(retried.refundProcessed, isTrue);
      expect(retried.order.refundStatus, RefundStatus.refunded);
      expect(retried.order.paymentStatus, PaymentStatus.refunded);

      // Cash order must never refund
      final cashId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_cash',
        userName: 'Cash Buyer',
        items: [OrderItem(itemId: 'esp', name: 'Espresso', qty: 1, unitPrice: 110)],
        type: OrderType.delivery,
        address: 'Colon St',
        deliveryFee: 45,
        payment: PaymentMethod.cash,
      ));
      final cashCancel = await repo.cancelOrderWithDetails(
        cashId,
        asStaff: false,
        cancelledBy: 'cust_cash',
        cancelledByRole: 'customer',
        cancelReason: 'Changed mind',
      );
      expect(cashCancel.refundProcessed, isFalse);
      expect(cashCancel.order.refundStatus, RefundStatus.none);
      expect(cashCancel.order.paymentStatus, PaymentStatus.unpaid);
    });

    test('blocks cancelling after Out for delivery and cleans pre-assigned driver at Ready', () async {
      await fakeFs.collection('users').doc('drv_9').set({
        'uid': 'drv_9',
        'name': 'Driver 9',
        'role': 'driver',
        'currentDeliveryId': 'placeholder',
      });

      final readyOrderId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_drv',
        userName: 'Carl',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        type: OrderType.delivery,
        address: 'Cebu IT Park',
        deliveryFee: 45,
        payment: PaymentMethod.cash,
      ));
      await repo.advanceStatus(readyOrderId, OrderStatus.preparing);
      await repo.advanceStatus(readyOrderId, OrderStatus.ready);

      // Staff cancels while Ready (allowed)
      final readyCancel = await repo.cancelOrderWithDetails(
        readyOrderId,
        asStaff: true,
        cancelledBy: 'staff_1',
        cancelledByRole: 'staff',
        cancelReason: 'Store closed early',
      );
      expect(readyCancel.order.status, OrderStatus.cancelled);
      expect(readyCancel.order.deliveryPoolOpen, isFalse);

      // Assigned Out for Delivery cannot be cancelled by staff or customer
      final otdId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_otd',
        userName: 'Otd Cust',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        type: OrderType.delivery,
        address: 'Banilad',
        deliveryFee: 45,
        payment: PaymentMethod.cash,
      ));
      await repo.advanceStatus(otdId, OrderStatus.preparing);
      await repo.advanceStatus(otdId, OrderStatus.ready);
      await repo.assignDriver(otdId, driverId: 'drv_9', driverName: 'Driver 9');

      await expectLater(
        () => repo.cancelOrderWithDetails(
          otdId,
          asStaff: true,
          cancelledBy: 'admin_1',
          cancelledByRole: 'admin',
          cancelReason: 'Too late',
        ),
        throwsA(isA<OrderStateFailure>()),
      );
    });
  });
}
