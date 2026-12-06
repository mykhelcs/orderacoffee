import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/core/url_opener_stub.dart' as url_opener;
import 'package:orderacoffee/frontend/features/admin/admin_screen.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/driver/driver_screen.dart';
import 'package:orderacoffee/frontend/features/notifications/notifications_provider.dart';
import 'package:orderacoffee/frontend/features/notifications/notifications_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/features/staff/staff_screen.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';

class _TestAuthNotifier extends StateNotifier<AuthState> implements AuthNotifier {
  _TestAuthNotifier(UserProfile profile) : super(AuthState(profile: profile));

  @override
  Future<void> refreshProfile() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NotificationRepository.clearLocalNotificationsForTesting();
  });

  tearDown(() {
    url_opener.externalUrlLauncherOverride = null;
    NotificationRepository.clearLocalNotificationsForTesting();
  });

  group('1. Notifications — Clear All Action', () {
    testWidgets('Clear All button deletes all notifications cleanly from Firestore and UI',
        (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final notifRepo = NotificationRepository(firestore: fakeFs);
      const customer = UserProfile(
        uid: 'cust_clear_1',
        name: 'Ana Cruz',
        email: 'ana@cafego.ph',
        phone: '+63 917 111 2222',
        role: 'customer',
      );

      await fakeFs.collection('notifications').doc('n1').set({
        'recipientId': 'cust_clear_1',
        'recipientRole': 'customer',
        'recipientTarget': 'cust_clear_1',
        'orderId': 'ORD-1',
        'type': NotificationEventType.orderReceived,
        'title': 'Order #ORD1 Received',
        'message': 'We received your order.',
        'isRead': false,
        'createdAt': DateTime.now(),
      });
      await fakeFs.collection('notifications').doc('n2').set({
        'recipientId': 'cust_clear_1',
        'recipientRole': 'customer',
        'recipientTarget': 'cust_clear_1',
        'orderId': 'ORD-1',
        'type': NotificationEventType.orderReady,
        'title': 'Order #ORD1 Ready',
        'message': 'Your coffee is ready.',
        'isRead': true,
        'createdAt': DateTime.now(),
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _TestAuthNotifier(customer)),
            notificationRepositoryProvider.overrideWithValue(notifRepo),
          ],
          child: MaterialApp(
            theme: appLightTheme,
            home: const NotificationsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mark all read'), findsOneWidget);
      expect(find.byKey(const Key('clear_all_notifications_btn')), findsOneWidget);
      expect(find.text('Order #ORD1 Received'), findsOneWidget);

      await tester.tap(find.byKey(const Key('clear_all_notifications_btn')));
      await tester.pumpAndSettle();

      expect(find.text('All caught up!'), findsOneWidget);
      final remaining = await fakeFs.collection('notifications').get();
      expect(remaining.docs, isEmpty);
    });
  });

  group('2. Delivery Orders — Receive Cash moved from Staff to Driver', () {
    testWidgets('Staff KDS hides Receive Cash on COD Delivery orders across Received/Preparing/Ready',
        (tester) async {
      const staff = UserProfile(
        uid: 'staff_1',
        name: 'Barista Ken',
        email: 'staff@cafego.ph',
        phone: '+63 917 000 0002',
        role: 'staff',
      );

      final codPreparing = Order(
        id: 'ORD-COD-DELIVERY',
        userId: 'cust_1',
        userName: 'COD Delivery Customer',
        items: const [
          OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 150),
        ],
        subtotal: 150,
        deliveryFee: 45,
        total: 195,
        type: OrderType.delivery,
        address: 'Ayala Center Cebu',
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        status: OrderStatus.preparing,
        createdAt: DateTime.now(),
      );

      final codReady = codPreparing.copyWith(
        id: 'ORD-COD-READY',
        userName: 'COD Ready Customer',
        status: OrderStatus.ready,
      );

      final unpaidPickup = Order(
        id: 'ORD-PICKUP-UNPAID',
        userId: 'cust_2',
        userName: 'Unpaid Pickup Customer',
        items: const [
          OrderItem(itemId: 'americano', name: 'Americano', qty: 1, unitPrice: 120),
        ],
        subtotal: 120,
        total: 120,
        type: OrderType.pickup,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        status: OrderStatus.received,
        createdAt: DateTime.now(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _TestAuthNotifier(staff)),
            liveQueueStreamProvider.overrideWith(
              (ref) => Stream.value([codPreparing, codReady, unpaidPickup]),
            ),
            cancelledOrdersStreamProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
          ],
          child: MaterialApp(
            theme: appLightTheme,
            home: const StaffScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Only the non-delivery unpaid pickup order should show "Receive Cash"
      expect(find.text('Receive Cash'), findsOneWidget);
      expect(find.text('Awaiting Rider Pickup'), findsOneWidget);
    });
  });

  group('3 & 4. Driver Incoming Order Alerts, Clarified GPS & Call Customer Fallback', () {
    test('orderReady for Delivery dispatches role:driver notification received by driver stream',
        () async {
      final fakeFs = FakeFirebaseFirestore();
      final notifRepo = NotificationRepository(firestore: fakeFs);

      final deliveryOrder = Order(
        id: 'ORD-DELIV-99',
        userId: 'cust_99',
        userName: 'Marco Polo',
        customerPhone: '+63 917 999 8888',
        items: const [
          OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 160),
        ],
        subtotal: 160,
        deliveryFee: 45,
        total: 205,
        type: OrderType.delivery,
        address: 'Cebu IT Park',
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        status: OrderStatus.ready,
        createdAt: DateTime.now(),
      );

      await notifRepo.dispatchOrderEventNotifications(
        order: deliveryOrder,
        eventType: NotificationEventType.orderReady,
        actorId: 'staff_1',
        actorRole: 'staff',
      );

      final driverNotifs = await notifRepo
          .watchNotificationsForUser(uid: 'driver_1', role: 'driver')
          .first;
      expect(driverNotifs.length, 1);
      expect(driverNotifs.first.recipientTarget, 'role:driver');
      expect(driverNotifs.first.title, contains('New Delivery Ready'));
    });

    testWidgets(
        'Online Driver receives immediate alert banner on new ready delivery; GPS labels are clear and Call Customer opens fallback sheet cleanly',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const driver = UserProfile(
        uid: 'driver_1',
        name: 'Rider Juan',
        email: 'driver@cafego.ph',
        phone: '+63 917 123 4567',
        role: 'driver',
        vehicleType: 'motorcycle',
        vehicleNumber: 'CEB-123',
        isAvailable: true,
      );

      final controller = StreamController<List<Order>>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _TestAuthNotifier(driver)),
            deliveryOrdersStreamProvider.overrideWith((ref) => controller.stream),
          ],
          child: MaterialApp(
            theme: appLightTheme,
            home: const DriverScreen(),
          ),
        ),
      );

      // Initial empty seed
      controller.add(const []);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      // New ready delivery arrives while driver is Online!
      final incomingOrder = Order(
        id: 'ORD-NEW-ARRIVAL',
        userId: 'cust_5',
        userName: 'Elena Gomez',
        customerPhone: '+63 917 555 9090',
        customerBackupPhone: '+63 918 444 1212',
        items: const [
          OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 155),
        ],
        subtotal: 155,
        deliveryFee: 45,
        total: 200,
        type: OrderType.delivery,
        address: 'IT Park Tower 2',
        deliveryLat: 10.33,
        deliveryLng: 123.91,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        status: OrderStatus.ready,
        createdAt: DateTime.now(),
      );
      controller.add([incomingOrder]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // Alert banner + SnackBar appear immediately
      expect(find.byKey(const Key('driver_incoming_order_alert')), findsOneWidget);
      expect(find.text('New Delivery Order Arrived!'), findsOneWidget);

      // Switch order to Out for Delivery to verify GPS clarity + Call Customer fallback sheet
      controller.add([
        incomingOrder.copyWith(
          status: OrderStatus.outForDelivery,
          driverId: driver.uid,
          driverName: driver.name,
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('RIDER GPS CONTROLS'), findsOneWidget);
      expect(find.text('REAL-TIME'), findsOneWidget);
      expect(find.text('DEMO / MANUAL'), findsOneWidget);
      expect(find.text('Share Live Device GPS'), findsOneWidget);
      expect(find.text('Advance Rider GPS'), findsOneWidget);
      expect(find.textContaining('Receive Cash on Delivery'), findsOneWidget);

      // Simulate desktop/non-dialer environment returning false -> opens Contact Customer sheet cleanly
      url_opener.externalUrlLauncherOverride = (url) async => false;
      await tester.ensureVisible(find.text('Call Customer'));
      await tester.pump();
      await tester.tap(find.text('Call Customer'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('driver_contact_customer_sheet')), findsOneWidget);
      expect(find.text('Contact Elena Gomez'), findsOneWidget);
      expect(find.text('+639175559090'), findsOneWidget);
      expect(find.text('+639184441212'), findsOneWidget);
    });
  });

  group('5. Admin Analytics — Weekly / Monthly / Annually Time-Period Filters', () {
    testWidgets('Switching Weekly, Monthly, and Annually updates KPI revenue and chart title',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime.now();
      const admin = UserProfile(
        uid: 'admin_1',
        name: 'Admin Boss',
        email: 'admin@cafego.ph',
        phone: '+63 917 000 0001',
        role: 'admin',
      );

      final weekOrder = Order(
        id: 'ORD-W',
        userId: 'c1',
        userName: 'Customer W',
        items: const [
          OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 180),
        ],
        subtotal: 180,
        total: 180,
        type: OrderType.pickup,
        payment: PaymentMethod.card,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.completed,
        createdAt: now.subtract(const Duration(days: 1)),
        updatedAt: now.subtract(const Duration(days: 1)),
      );

      // Earlier in same year (at least 35 days ago, clamped to Jan 2 of current year)
      final earlierThisYear = DateTime(now.year, 1, 2, 10, 0);
      final yearOrder = Order(
        id: 'ORD-Y',
        userId: 'c2',
        userName: 'Customer Y',
        items: const [
          OrderItem(itemId: 'mocha', name: 'Iced Mocha', qty: 2, unitPrice: 250),
        ],
        subtotal: 500,
        total: 500,
        type: OrderType.pickup,
        payment: PaymentMethod.card,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.completed,
        createdAt: earlierThisYear,
        updatedAt: earlierThisYear,
      );

      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => _TestAuthNotifier(admin)),
            orderRepositoryProvider.overrideWithValue(orderRepo),
            allOrdersStreamProvider.overrideWith(
              (ref) => Stream.value([weekOrder, yearOrder]),
            ),
            liveQueueStreamProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
          ],
          child: MaterialApp(
            theme: appLightTheme,
            home: const AdminScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Analytics tab
      await tester.tap(find.text('Analytics'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('admin_analytics_period_selector')), findsOneWidget);
      expect(find.text('Weekly Revenue'), findsOneWidget);
      expect(find.text('Weekly Revenue & Demand'), findsOneWidget);

      // Tap Monthly
      await tester.tap(find.byKey(const Key('analytics_period_monthly')));
      await tester.pumpAndSettle();
      expect(find.text('Monthly Revenue'), findsOneWidget);
      expect(find.text('Monthly Revenue & Demand'), findsOneWidget);

      // Tap Annually -> includes both weekOrder + yearOrder (680 total, 2 completed)
      await tester.tap(find.byKey(const Key('analytics_period_annually')));
      await tester.pumpAndSettle();
      expect(find.text('Annual Revenue'), findsOneWidget);
      expect(find.text('Annual Revenue & Demand'), findsOneWidget);
      expect(find.text('2 completed'), findsOneWidget);
    });
  });
}
