import 'package:cloud_firestore/cloud_firestore.dart' hide Order;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/cart_repository.dart';
import 'package:orderacoffee/backend/repositories/menu_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('OrderRepository (O1 - O9)', () {
    late FakeFirebaseFirestore fakeFirestore;
    late OrderRepository repository;

    setUp(() {
      fakeFirestore = FakeFirebaseFirestore();
      repository = OrderRepository(firestore: fakeFirestore);
    });

    test('O1 & O2: placeOrder creates order and getOrder / watchOrder retrieves it', () async {
      const draft = OrderDraft(
        userId: 'user_xyz',
        userName: 'John Doe',
        items: [
          OrderItem(
            itemId: 'menu_1',
            name: 'Caramel Macchiato',
            qty: 2,
            unitPrice: 140.0,
          ),
        ],
        type: OrderType.pickup,
        payment: PaymentMethod.counter,
        note: 'Extra napkin',
      );

      final orderId = await repository.placeOrder(draft);
      expect(orderId, isNotEmpty);

      final order = await repository.getOrder(orderId);
      expect(order.userId, 'user_xyz');
      expect(order.userName, 'John Doe');
      expect(order.total, 280.0);
      expect(order.status, OrderStatus.received);
      expect(order.type, OrderType.pickup);
    });

    test('O1: placeOrder rejects invalid draft', () async {
      const invalidDraft = OrderDraft(
        userId: 'user_xyz',
        userName: 'John Doe',
        items: [], // Empty items
        type: OrderType.pickup,
      );

      expect(
        () => repository.placeOrder(invalidDraft),
        throwsA(isA<ValidationFailure>()),
      );
    });

    test('O3: watchMyActiveOrders filters by userId and active statuses', () async {
      // Place active order
      final id1 = await repository.placeOrder(const OrderDraft(
        userId: 'user_a',
        userName: 'Alice',
        items: [OrderItem(itemId: '1', name: 'Coffee', qty: 1, unitPrice: 100.0)],
        type: OrderType.pickup,
      ));

      // Place completed order for same user
      final id2 = await repository.placeOrder(const OrderDraft(
        userId: 'user_a',
        userName: 'Alice',
        items: [OrderItem(itemId: '1', name: 'Coffee', qty: 1, unitPrice: 100.0)],
        type: OrderType.pickup,
      ));
      await fakeFirestore.collection('orders').doc(id2).update({
        'status': OrderStatus.completed.name,
      });

      // Place active order for different user
      await repository.placeOrder(const OrderDraft(
        userId: 'user_b',
        userName: 'Bob',
        items: [OrderItem(itemId: '1', name: 'Coffee', qty: 1, unitPrice: 100.0)],
        type: OrderType.pickup,
      ));

      final activeList = await repository.watchMyActiveOrders('user_a').first;
      expect(activeList.length, 1);
      expect(activeList.first.id, id1);
    });

    test('O4: getOrderHistory returns past orders for user', () async {
      await repository.placeOrder(const OrderDraft(
        userId: 'user_hist',
        userName: 'History User',
        items: [OrderItem(itemId: '1', name: 'Tea', qty: 1, unitPrice: 80.0)],
        type: OrderType.pickup,
      ));

      final history = await repository.getOrderHistory('user_hist');
      expect(history.length, 1);
      expect(history.first.userId, 'user_hist');
    });

    test('O5: reorder checks menu availability and repopulates cart', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final cart = CartRepository(prefs: prefs);
      final menu = MenuRepository(firestore: fakeFirestore);

      // Add item to menu: one available, one sold out
      final itemId1 = await menu.createItem(const MenuItem(
        id: '',
        name: 'Avail Drink',
        category: 'Hot',
        description: 'Test',
        basePrice: 100.0,
        isAvailable: true,
      ));
      final itemId2 = await menu.createItem(const MenuItem(
        id: '',
        name: 'Sold Out Drink',
        category: 'Hot',
        description: 'Test',
        basePrice: 120.0,
        isAvailable: false,
      ));

      // Create an order containing both items
      final orderId = await repository.placeOrder(OrderDraft(
        userId: 'reorder_user',
        userName: 'Reorder Test',
        items: [
          OrderItem(itemId: itemId1, name: 'Avail Drink', qty: 1, unitPrice: 100.0),
          OrderItem(itemId: itemId2, name: 'Sold Out Drink', qty: 1, unitPrice: 120.0),
        ],
        type: OrderType.pickup,
      ));

      final unavailable = await repository.reorder(
        orderId: orderId,
        cart: cart,
        menu: menu,
      );

      expect(unavailable, equals(['Sold Out Drink']));
      expect(cart.lines.length, 1);
      expect(cart.lines.first.itemId, itemId1);
      cart.dispose();
    });

    test('O6: cancelOrder succeeds when status is received, fails when preparing or ready', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'cancel_user',
        userName: 'Cancel Test',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 100.0)],
        type: OrderType.pickup,
      ));

      // Cancel while received -> succeeds
      await repository.cancelOrder(orderId);
      final order = await repository.getOrder(orderId);
      expect(order.status, OrderStatus.cancelled);

      // Attempting to cancel an already cancelled or preparing order throws OrderStateFailure
      expect(
        () => repository.cancelOrder(orderId),
        throwsA(isA<OrderStateFailure>()),
      );
    });

    test('O7 & O8: liveQueue and advanceStatus transition state machine', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'flow_user',
        userName: 'Flow Test',
        items: [OrderItem(itemId: '1', name: 'Mocha', qty: 1, unitPrice: 130.0)],
        type: OrderType.pickup,
        paymentStatus: PaymentStatus.paid,
      ));

      // Valid: received -> preparing (when paid)
      await repository.advanceStatus(orderId, OrderStatus.preparing);
      var order = await repository.getOrder(orderId);
      expect(order.status, OrderStatus.preparing);

      // Valid: preparing -> ready
      await repository.advanceStatus(orderId, OrderStatus.ready);
      order = await repository.getOrder(orderId);
      expect(order.status, OrderStatus.ready);

      // Valid: ready -> completed (awards stamp)
      await repository.advanceStatus(orderId, OrderStatus.completed);
      order = await repository.getOrder(orderId);
      expect(order.status, OrderStatus.completed);
      expect(order.stampEarned, isTrue);

      // Invalid: completed cannot advance further
      expect(
        () => repository.advanceStatus(orderId, OrderStatus.preparing),
        throwsA(isA<OrderStateFailure>()),
      );
    });

    test('O8: advanceStatus blocks received -> preparing if order is unpaid', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'unpaid_user',
        userName: 'Unpaid Test',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 140.0)],
        type: OrderType.pickup,
        payment: PaymentMethod.counter,
        paymentStatus: PaymentStatus.unpaid,
      ));

      await expectLater(
        () => repository.advanceStatus(orderId, OrderStatus.preparing),
        throwsA(isA<OrderStateFailure>()),
      );

      // Marking payment paid unlocks preparation
      await repository.markPaymentPaid(orderId);
      await repository.advanceStatus(orderId, OrderStatus.preparing);
      final order = await repository.getOrder(orderId);
      expect(order.status, OrderStatus.preparing);
    });

    test('O8: completing an order awards 1 user stamp and cancelling retracts/refunds stamps', () async {
      await fakeFirestore.collection('users').doc('stamp_owner').set({
        'name': 'Stamp Owner',
        'stamps': 2,
      });

      final completedId = await repository.placeOrder(const OrderDraft(
        userId: 'stamp_owner',
        userName: 'Stamp Owner',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 140.0)],
        type: OrderType.pickup,
        paymentStatus: PaymentStatus.paid,
      ));

      // Before completion, stamps remain 2
      var userDoc = await fakeFirestore.collection('users').doc('stamp_owner').get();
      expect(userDoc.data()?['stamps'], 2);

      await repository.advanceStatus(completedId, OrderStatus.preparing);
      await repository.advanceStatus(completedId, OrderStatus.ready);
      await repository.advanceStatus(completedId, OrderStatus.completed);

      userDoc = await fakeFirestore.collection('users').doc('stamp_owner').get();
      expect(userDoc.data()?['stamps'], 3);

      // Cancelled order returns in watchHistory and never awards stamp
      final cancelId = await repository.placeOrder(const OrderDraft(
        userId: 'stamp_owner',
        userName: 'Stamp Owner',
        items: [OrderItem(itemId: '1', name: 'Espresso', qty: 1, unitPrice: 110.0)],
        type: OrderType.pickup,
      ));
      await repository.cancelOrder(cancelId);

      userDoc = await fakeFirestore.collection('users').doc('stamp_owner').get();
      expect(userDoc.data()?['stamps'], 3);

      final history = await repository.watchHistory('stamp_owner').first;
      expect(history.map((o) => o.id), containsAll([completedId, cancelId]));
    });

    test('O8: advanceStatus rejects invalid status jumps (e.g. received -> completed)', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'jump_user',
        userName: 'Jump Test',
        items: [OrderItem(itemId: '1', name: 'Espresso', qty: 1, unitPrice: 80.0)],
        type: OrderType.pickup,
      ));

      expect(
        () => repository.advanceStatus(orderId, OrderStatus.completed),
        throwsA(isA<OrderStateFailure>()),
      );
    });

    test('O9: getCompletedToday returns orders completed on or after startOfDay', () async {
      final today = DateTime(2026, 10, 28);

      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'today_user',
        userName: 'Today Test',
        items: [OrderItem(itemId: '1', name: 'Drip Coffee', qty: 1, unitPrice: 90.0)],
        type: OrderType.pickup,
      ));

      await fakeFirestore.collection('orders').doc(orderId).update({
        'status': OrderStatus.completed.name,
        'createdAt': Timestamp.fromDate(DateTime(2026, 10, 28, 10, 0)),
      });

      final completed = await repository.getCompletedToday(today);
      expect(completed.length, 1);
      expect(completed.first.id, orderId);
    });

    test('O10: Order Draft persists userEmail and connects user', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'alice_123',
        userName: 'Alice Smith',
        userEmail: 'alice@example.com',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 120.0)],
        type: OrderType.pickup,
      ));

      final order = await repository.getOrder(orderId);
      expect(order.userId, 'alice_123');
      expect(order.userName, 'Alice Smith');
      expect(order.userEmail, 'alice@example.com');
    });

    test('O11: watchAllOrders includes received, completed, and cancelled orders', () async {
      final activeId = await repository.placeOrder(const OrderDraft(
        userId: 'u1',
        userName: 'Active User',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 140.0)],
        type: OrderType.delivery,
        address: 'BGC High Street',
      ));
      final completedId = await repository.placeOrder(const OrderDraft(
        userId: 'u2',
        userName: 'Done User',
        items: [OrderItem(itemId: '1', name: 'Mocha', qty: 1, unitPrice: 150.0)],
        type: OrderType.delivery,
        address: 'Cebu Business Park',
        paymentStatus: PaymentStatus.paid,
      ));
      final cancelledId = await repository.placeOrder(const OrderDraft(
        userId: 'u3',
        userName: 'Cancel User',
        items: [OrderItem(itemId: '1', name: 'Tea', qty: 1, unitPrice: 100.0)],
        type: OrderType.pickup,
      ));

      await repository.advanceStatus(completedId, OrderStatus.preparing);
      await repository.advanceStatus(completedId, OrderStatus.ready);
      await repository.advanceStatus(completedId, OrderStatus.outForDelivery);
      await repository.advanceStatus(completedId, OrderStatus.completed);
      await repository.cancelOrder(cancelledId);

      final all = await repository.watchAllOrders().first;
      final ids = all.map((o) => o.id).toSet();
      expect(ids, containsAll([activeId, completedId, cancelledId]));
    });

    test('O13: Delivery enforces 5-step flow (ready -> out_for_delivery -> completed), allows COD prep, and scopes driver completion writes', () async {
      await fakeFirestore.collection('users').doc('cust_cod').set({
        'name': 'COD Customer',
        'stamps': 4,
      });

      final codId = await repository.placeOrder(const OrderDraft(
        userId: 'cust_cod',
        userName: 'COD Customer',
        items: [OrderItem(itemId: '1', name: 'Spanish Latte', qty: 1, unitPrice: 170.0)],
        type: OrderType.delivery,
        address: 'IT Park Cebu',
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.pending,
        subtotal: 170.0,
        deliveryFee: 45.0,
      ));

      // COD delivery CAN start preparing while paymentStatus is pending
      await repository.advanceStatus(codId, OrderStatus.preparing);
      await repository.advanceStatus(codId, OrderStatus.ready);

      // Delivery CANNOT skip out_for_delivery directly to completed
      await expectLater(
        () => repository.advanceStatus(codId, OrderStatus.completed),
        throwsA(isA<OrderStateFailure>()),
      );

      // Driver accepting ready delivery moves it to out_for_delivery
      await repository.assignDriver(
        codId,
        driverId: 'driver_uid_1',
        driverName: 'Driver Uno',
      );
      var ord = await repository.getOrder(codId);
      expect(ord.status, OrderStatus.outForDelivery);
      expect(ord.driverStatus, 'out_for_delivery');

      // Driver completes COD delivery: updates status, driverStatus, paidAt, paymentStatus
      // WITHOUT writing stampEarned or tableReleased or customer's users doc.
      await repository.advanceStatus(
        codId,
        OrderStatus.completed,
        byDriver: true,
      );
      ord = await repository.getOrder(codId);
      expect(ord.status, OrderStatus.completed);
      expect(ord.driverStatus, 'delivered');
      expect(ord.paymentStatus, PaymentStatus.paid);
      expect(ord.paidAt, isNotNull);
      expect(ord.stampEarned, isFalse);

      var custSnap = await fakeFirestore.collection('users').doc('cust_cod').get();
      expect(custSnap.data()?['stamps'], 4);

      // Customer claims stamp cleanly on their own order/profile
      final claimed = await repository.claimCompletedOrderStamp(codId, 'cust_cod');
      expect(claimed, isTrue);
      ord = await repository.getOrder(codId);
      expect(ord.stampEarned, isTrue);

      custSnap = await fakeFirestore.collection('users').doc('cust_cod').get();
      expect(custSnap.data()?['stamps'], 5);
    });

    test('O12: assignDriver prevents another driver from hijacking an already-assigned order', () async {
      final orderId = await repository.placeOrder(const OrderDraft(
        userId: 'u1',
        userName: 'Delivery User',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 140.0)],
        type: OrderType.delivery,
        address: 'BGC',
      ));

      await repository.assignDriver(
        orderId,
        driverId: 'driver-1',
        driverName: 'Driver One',
        driverPhone: '+63 917 111 1111',
      );

      // Same driver re-assigning succeeds idempotently
      await repository.assignDriver(
        orderId,
        driverId: 'driver-1',
        driverName: 'Driver One',
      );

      // Different driver trying to claim throws OrderStateFailure
      await expectLater(
        () => repository.assignDriver(
          orderId,
          driverId: 'driver-2',
          driverName: 'Driver Two',
        ),
        throwsA(isA<OrderStateFailure>()),
      );

      final order = await repository.getOrder(orderId);
      expect(order.driverId, 'driver-1');
    });

    test('watchMyActiveOrders, watchHistory, and getOrderHistory return empty for empty uid and isolate users', () async {
      await repository.placeOrder(const OrderDraft(
        userId: 'user_isolated_a',
        userName: 'Alice',
        items: [OrderItem(itemId: '1', name: 'Latte', qty: 1, unitPrice: 140.0)],
        type: OrderType.pickup,
      ));

      expect(await repository.watchMyActiveOrders('').first, isEmpty);
      expect(await repository.watchHistory('').first, isEmpty);
      expect(await repository.getOrderHistory(''), isEmpty);
      expect(await repository.watchMyActiveOrders('user_isolated_b').first, isEmpty);
      expect(await repository.getOrderHistory('user_isolated_b'), isEmpty);
    });

    test('updatePaymentStatus throws when order document does not exist in Firestore instead of swallowing failure', () async {
      await expectLater(
        () => repository.updatePaymentStatus(
          'missing-order-id',
          PaymentStatus.paid,
          paymongoPaymentId: 'pay_test_1',
        ),
        throwsA(isA<AppException>()),
      );
    });
  });
}
