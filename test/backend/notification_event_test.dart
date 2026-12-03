import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';

void main() {
  group('NotificationRepository Event Matrix & Scoping', () {
    late FakeFirebaseFirestore fakeFs;
    late NotificationRepository repo;

    setUp(() {
      NotificationRepository.clearLocalNotificationsForTesting();
      fakeFs = FakeFirebaseFirestore();
      repo = NotificationRepository(firestore: fakeFs);
    });

    const baseDeliveryOrder = Order(
      id: 'ord-notif-1',
      userId: 'cust_1',
      userName: 'Marco Santos',
      customerPhone: '+63 917 555 1234',
      items: [OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 145)],
      subtotal: 145,
      deliveryFee: 45,
      total: 190,
      type: OrderType.delivery,
      address: 'Ayala Center Cebu',
      deliveryLat: 10.3181,
      deliveryLng: 123.9052,
      payment: PaymentMethod.card,
      paymentStatus: PaymentStatus.paid,
      stripePaymentMethodId: 'pm_secret_should_never_leak',
      status: OrderStatus.received,
      driverId: 'drv_1',
      driverName: 'Rider Juan',
    );

    test('idempotently creates notifications once per event and never leaks card data', () async {
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder,
        eventType: NotificationEventType.orderReceived,
      );
      // Duplicate fire for same event must not create duplicate docs
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder,
        eventType: NotificationEventType.orderReceived,
      );

      final snap = await fakeFs.collection('notifications').get();
      expect(snap.docs.length, 2); // cust_1 + role:staff

      final custNotifs = await repo
          .watchNotificationsForUser(uid: 'cust_1', role: 'customer')
          .first;
      final staffNotifs = await repo
          .watchNotificationsForUser(uid: 'staff_1', role: 'staff')
          .first;
      final otherCustNotifs = await repo
          .watchNotificationsForUser(uid: 'cust_other', role: 'customer')
          .first;

      expect(custNotifs.length, 1);
      expect(staffNotifs.length, 1);
      expect(otherCustNotifs, isEmpty);

      for (final d in snap.docs) {
        final keys = d.data().keys.toSet();
        expect(keys.contains('stripePaymentMethodId'), isFalse);
        expect(keys.contains('cardNumber'), isFalse);
        expect(keys.contains('cvc'), isFalse);
      }
    });

    test('driver assigned & cancelled notify strictly assigned driver and include reason/actor', () async {
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder,
        eventType: NotificationEventType.driverAssigned,
        actorId: 'drv_1',
        actorRole: 'driver',
      );
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder.copyWith(
          status: OrderStatus.cancelled,
          cancelledBy: 'staff_1',
          cancelledByRole: 'staff',
          cancelReason: 'Customer requested cancellation',
        ),
        eventType: NotificationEventType.orderCancelled,
        actorId: 'staff_1',
        actorRole: 'staff',
        cancelReason: 'Customer requested cancellation',
        previousDriverId: 'drv_1',
      );

      final drv1Notifs = await repo
          .watchNotificationsForUser(uid: 'drv_1', role: 'driver')
          .first;
      final drv2Notifs = await repo
          .watchNotificationsForUser(uid: 'drv_2', role: 'driver')
          .first;
      final adminNotifs = await repo
          .watchNotificationsForUser(uid: 'admin_1', role: 'admin')
          .first;

      expect(drv1Notifs.length, 2); // assigned + cancelled
      expect(drv1Notifs.any((n) => n.customerPhone == '+63 917 555 1234'), isTrue);
      expect(drv1Notifs.any((n) => n.message.contains('Customer requested cancellation')), isTrue);
      expect(drv2Notifs, isEmpty);

      expect(adminNotifs.length, 1);
      expect(adminNotifs.first.message, contains('Staff'));
      expect(adminNotifs.first.message, contains('Customer requested cancellation'));

      // markAsRead updates isRead
      await repo.markAsRead(drv1Notifs.first.id);
      final updatedDrv = await repo
          .watchNotificationsForUser(uid: 'drv_1', role: 'driver')
          .first;
      expect(updatedDrv.where((n) => n.isRead).length, 1);
    });

    test('refund and failed payment notify customer and admin without leaking to staff/driver', () async {
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder,
        eventType: NotificationEventType.paymentFailed,
        failureReason: 'Insufficient funds',
      );
      await repo.dispatchOrderEventNotifications(
        order: baseDeliveryOrder,
        eventType: NotificationEventType.refundRefunded,
        refundAmount: 190.0,
      );

      final custNotifs = await repo
          .watchNotificationsForUser(uid: 'cust_1', role: 'customer')
          .first;
      final adminNotifs = await repo
          .watchNotificationsForUser(uid: 'admin_1', role: 'admin')
          .first;
      final staffNotifs = await repo
          .watchNotificationsForUser(uid: 'staff_1', role: 'staff')
          .first;

      expect(custNotifs.length, 2);
      expect(adminNotifs.length, 2);
      expect(staffNotifs, isEmpty);
    });
  });
}
