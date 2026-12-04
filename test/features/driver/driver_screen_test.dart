import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/core/url_opener_stub.dart' as url_opener;
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/driver/driver_provider.dart';
import 'package:orderacoffee/frontend/features/driver/driver_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';

class FakeAuthNotifier extends StateNotifier<AuthState> implements AuthNotifier {
  FakeAuthNotifier(UserProfile profile) : super(AuthState(profile: profile));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('DriverScreen Delivery Cockpit Widget Tests', () {
    const testDriver = UserProfile(
      uid: 'driver_test_uid',
      name: 'Rider Juan',
      email: 'driver@cafego.ph',
      phone: '+63 917 123 4567',
      role: 'driver',
      vehicleType: 'motorcycle',
      vehicleNumber: 'XYZ-7890',
      isAvailable: true,
      averageRating: 4.8,
    );

    final readyOrders = [
      Order(
        id: 'ORD-DELIVERY-1',
        userId: 'cust_9',
        userName: 'Pia Wurtzbach',
        items: const [
          OrderItem(
            itemId: 'item_cold_brew',
            name: 'Signature Cold Brew',
            unitPrice: 160.0,
            qty: 2,
          ),
        ],
        subtotal: 320.0,
        deliveryFee: 45.0,
        total: 365.0,
        type: OrderType.delivery,
        address: 'Cebu IT Park Unit 401',
        status: OrderStatus.ready,
        payment: PaymentMethod.cash,
        createdAt: DateTime.now(),
      ),
      Order(
        id: 'ORD-DELIVERY-PREP',
        userId: 'cust_10',
        userName: 'Hidden Preparing Order',
        items: const [
          OrderItem(
            itemId: 'item_latte',
            name: 'Latte',
            unitPrice: 140.0,
            qty: 1,
          ),
        ],
        subtotal: 140.0,
        deliveryFee: 45.0,
        total: 185.0,
        type: OrderType.delivery,
        address: 'Ayala Center Cebu',
        status: OrderStatus.preparing,
        payment: PaymentMethod.gcash,
        paymentStatus: PaymentStatus.paid,
        createdAt: DateTime.now(),
      ),
    ];

    Widget createDriverTestWidget({List<Order>? orders}) {
      return ProviderScope(
        overrides: [
          authProvider.overrideWith((ref) => FakeAuthNotifier(testDriver)),
          deliveryOrdersStreamProvider.overrideWith((ref) => Stream.value(orders ?? readyOrders)),
        ],
        child: const MaterialApp(
          home: DriverScreen(),
        ),
      );
    }

    testWidgets('Renders Driver Header, Vehicle badge, Online switch, and Available Orders Pool', (tester) async {
      await tester.pumpWidget(createDriverTestWidget());
      await tester.pumpAndSettle();

      // Header verification
      expect(find.text('DRIVER WORKSPACE'), findsOneWidget);
      expect(find.text('Rider Juan'), findsOneWidget);
      expect(find.textContaining('Motorcycle • XYZ-7890 • ⭐ 4.8'), findsOneWidget);
      expect(find.text('Online'), findsOneWidget);

      // Available Ready Delivery Queue shows ONLY ready orders, hiding preparing orders
      expect(find.text('Ready for Pickup & Delivery (1)'), findsOneWidget);
      expect(find.text('Pia Wurtzbach'), findsOneWidget);
      expect(find.text('Hidden Preparing Order'), findsNothing);
      expect(find.text('+₱45 Fee'), findsOneWidget);
      expect(find.text('Out for Delivery'), findsOneWidget);
    });

    testWidgets('Tapping Out for Delivery switches to Active Delivery with Live GPS Tracker', (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(),
        firestore: fakeFs,
      );
      await userRepo.createProfile(testDriver);
      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_9',
        userName: 'Pia Wurtzbach',
        items: [
          OrderItem(
            itemId: 'item_cold_brew',
            name: 'Signature Cold Brew',
            unitPrice: 160.0,
            qty: 2,
          ),
        ],
        subtotal: 320.0,
        deliveryFee: 45.0,
        type: OrderType.delivery,
        address: 'Cebu IT Park Unit 401',
        payment: PaymentMethod.cash,
      ));
      await orderRepo.advanceStatus(orderId, OrderStatus.preparing);
      await orderRepo.advanceStatus(orderId, OrderStatus.ready);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            userRepositoryProvider.overrideWithValue(userRepo),
            authRepositoryProvider.overrideWithValue(authRepo),
            authProvider.overrideWith((ref) => FakeAuthNotifier(testDriver)),
          ],
          child: const MaterialApp(
            home: DriverScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Toggle Out for Delivery as confirmation of pickup
      await tester.tap(find.text('Out for Delivery'));
      await tester.pumpAndSettle();

      // Active view verification (order transitioned ready -> out_for_delivery)
      expect(find.text('ACTIVE DELIVERY IN PROGRESS'), findsOneWidget);
      expect(find.byType(LiveOrderMap), findsOneWidget);
      expect(find.textContaining('Cebu IT Park Unit 401'), findsWidgets);
      expect(find.text('Call Customer'), findsOneWidget);
      expect(find.text('Advance Rider GPS'), findsOneWidget);
      expect(find.textContaining('Complete & Collect'), findsOneWidget);

      final notifs = await fakeFs
          .collection('notifications')
          .where('recipientTarget', isEqualTo: 'cust_9')
          .get();
      expect(
        notifs.docs.any((d) => d.data()['type'] == 'out_for_delivery'),
        isTrue,
      );
    });

    testWidgets('Real OrderRepository stream includes completed deliveries for Today Earnings and persists online toggle', (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(),
        firestore: fakeFs,
      );

      await userRepo.createProfile(testDriver);

      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust-1',
        userName: 'Maria Clara',
        items: [
          OrderItem(
            itemId: 'latte',
            name: 'Latte',
            qty: 1,
            unitPrice: 150.0,
          ),
        ],
        type: OrderType.delivery,
        address: 'Ayala Center Cebu',
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.paid,
        subtotal: 150.0,
        deliveryFee: 45.0,
      ));
      await orderRepo.advanceStatus(orderId, OrderStatus.preparing);
      await orderRepo.advanceStatus(orderId, OrderStatus.ready);
      await orderRepo.assignDriver(
        orderId,
        driverId: testDriver.uid,
        driverName: testDriver.name,
      );
      final assignedOrder = await orderRepo.getOrder(orderId);
      expect(assignedOrder.status, OrderStatus.outForDelivery);
      await orderRepo.advanceStatus(orderId, OrderStatus.completed, byDriver: true);

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(orderRepo),
          userRepositoryProvider.overrideWithValue(userRepo),
          authRepositoryProvider.overrideWithValue(authRepo),
          authProvider.overrideWith((ref) => FakeAuthNotifier(testDriver)),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: DriverScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Completed order must appear in Driver earnings & trip count
      expect(find.text('1 trips'), findsOneWidget);
      expect(find.text('₱ 45'), findsOneWidget);

      // Toggle online switch off -> persists isAvailable = false in Firestore
      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      final driverDoc = await fakeFs.collection('users').doc(testDriver.uid).get();
      expect(driverDoc.data()?['isAvailable'], isFalse);
      expect(find.text('Offline'), findsOneWidget);
    });

    test('DriverNotifier.extractCustomerPhone parses Call Upon Arrival numbers from order note', () {
      const orderWithNote = Order(
        id: 'ORD-CALL-1',
        userId: 'u1',
        userName: 'Ana',
        items: [],
        total: 150.0,
        type: OrderType.delivery,
        payment: PaymentMethod.cash,
        status: OrderStatus.ready,
        note:
            'Meet at lobby • Call upon arrival (Phone: +63 917 555 1234, Backup: +63 918 222 3333)',
      );
      expect(
        DriverNotifier.extractCustomerPhone(orderWithNote),
        '+639175551234',
      );
      expect(
        DriverNotifier.extractBackupPhone(orderWithNote),
        '+639182223333',
      );
    });

    testWidgets('DriverScreen initializes toggle as Offline when profile.isAvailable is false', (tester) async {
      const offlineDriver = UserProfile(
        uid: 'driver_off_1',
        name: 'Rider Off',
        email: 'off@cafego.ph',
        phone: '+63 917 123 4567',
        role: 'driver',
        isAvailable: false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => FakeAuthNotifier(offlineDriver)),
            deliveryOrdersStreamProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: const MaterialApp(home: DriverScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Offline'), findsOneWidget);
      expect(find.text('You are Currently Offline'), findsOneWidget);
    });

    testWidgets('Call Customer dials tel:, Navigate opens Google Maps, and missing phone/GPS shows clear error', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final launchedUrls = <String>[];
      url_opener.externalUrlLauncherOverride = (url) async {
        launchedUrls.add(url);
        return true;
      };
      addTearDown(() => url_opener.externalUrlLauncherOverride = null);

      final orderWithPhoneAndGps = Order(
        id: 'ORD-DRV-NAV-1',
        userId: 'cust_nav',
        userName: 'Marco Santos',
        customerPhone: '+63 917 555 9876',
        customerBackupPhone: '+63 918 111 2222',
        items: const [
          OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150),
        ],
        subtotal: 150,
        deliveryFee: 45,
        total: 195,
        type: OrderType.delivery,
        address: 'Cebu Business Park',
        deliveryLat: 10.3181,
        deliveryLng: 123.9052,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        status: OrderStatus.outForDelivery,
        driverId: testDriver.uid,
        driverName: testDriver.name,
      );

      await tester.pumpWidget(createDriverTestWidget(orders: [orderWithPhoneAndGps]));
      await tester.pumpAndSettle();

      expect(find.textContaining('Customer Phone: +639175559876'), findsOneWidget);
      expect(find.textContaining('GPS Pin: 10.31810, 123.90520'), findsOneWidget);

      await tester.tap(find.text('Call Customer'));
      await tester.pumpAndSettle();
      expect(launchedUrls, contains('tel:+639175559876'));

      await tester.tap(find.text('Navigate'));
      await tester.pumpAndSettle();
      expect(
        launchedUrls,
        contains('https://www.google.com/maps/dir/?api=1&destination=10.3181,123.9052'),
      );
    });

    testWidgets('Call Customer and Navigate show clear errors when phone or GPS is missing', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final orderMissingData = Order(
        id: 'ORD-DRV-MISS',
        userId: 'cust_miss',
        userName: 'No Phone User',
        items: const [
          OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150),
        ],
        total: 195,
        type: OrderType.delivery,
        address: 'Unknown Street',
        payment: PaymentMethod.cash,
        status: OrderStatus.outForDelivery,
        driverId: testDriver.uid,
        driverName: testDriver.name,
      );

      await tester.pumpWidget(createDriverTestWidget(orders: [orderMissingData]));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Call Customer'));
      await tester.tap(find.text('Call Customer'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No customer phone available'), findsOneWidget);

      await tester.ensureVisible(find.text('Navigate'));
      await tester.tap(find.text('Navigate'));
      await tester.pumpAndSettle();
      expect(find.textContaining('No GPS coordinates attached'), findsOneWidget);
    });

    testWidgets('Complete & Collect updates COD order status=completed and paymentStatus=paid in Firestore', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(),
        firestore: fakeFs,
      );
      await userRepo.createProfile(testDriver);

      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_cod_driver',
        userName: 'Cod Customer',
        customerPhone: '+63 917 444 5555',
        items: [OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 145)],
        subtotal: 145,
        deliveryFee: 45,
        type: OrderType.delivery,
        address: 'Banilad Cebu',
        deliveryLat: 10.34,
        deliveryLng: 123.91,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
      ));
      await orderRepo.advanceStatus(orderId, OrderStatus.preparing);
      await orderRepo.advanceStatus(orderId, OrderStatus.ready);
      await orderRepo.assignDriver(
        orderId,
        driverId: testDriver.uid,
        driverName: testDriver.name,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            userRepositoryProvider.overrideWithValue(userRepo),
            authRepositoryProvider.overrideWithValue(authRepo),
            authProvider.overrideWith((ref) => FakeAuthNotifier(testDriver)),
          ],
          child: const MaterialApp(home: DriverScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.textContaining('Complete & Collect'));
      await tester.pumpAndSettle();

      final saved = await fakeFs.collection('orders').doc(orderId).get();
      expect(saved.data()?['status'], 'completed');
      expect(saved.data()?['paymentStatus'], 'paid');
      expect(saved.data()?['paidAt'], isNotNull);
    });

    testWidgets('Ready delivery pool order appears on DriverScreen and supports pull-to-refresh', (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(),
        firestore: fakeFs,
      );
      await userRepo.createProfile(testDriver);

      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_pool_1',
        userName: 'Pool Customer',
        customerPhone: '+63 917 888 9999',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        subtotal: 150,
        deliveryFee: 45,
        type: OrderType.delivery,
        address: 'Cebu Business Park',
        deliveryLat: 10.318,
        deliveryLng: 123.905,
        payment: PaymentMethod.cash,
      ));
      await orderRepo.advanceStatus(orderId, OrderStatus.preparing);
      await orderRepo.advanceStatus(orderId, OrderStatus.ready);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            userRepositoryProvider.overrideWithValue(userRepo),
            authRepositoryProvider.overrideWithValue(authRepo),
            authProvider.overrideWith((ref) => FakeAuthNotifier(testDriver)),
          ],
          child: const MaterialApp(home: DriverScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Order marked Ready shows up automatically on single-driver dashboard
      expect(find.text('Ready for Pickup & Delivery (1)'), findsOneWidget);
      expect(find.text('Pool Customer'), findsOneWidget);
      expect(find.text('Out for Delivery'), findsOneWidget);

      // Pull-to-refresh RefreshIndicator is present and responds to downward drag
      expect(find.byType(RefreshIndicator), findsOneWidget);
      await tester.drag(find.text('Pool Customer'), const Offset(0, 300));
      await tester.pumpAndSettle();
      expect(find.text('Pool Customer'), findsOneWidget);
    });

    testWidgets('Single driver sees ready & active delivery orders regardless of stale driverId or deliveryPoolOpen', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final staleAssignedReady = Order(
        id: 'ORD-STALE-READY',
        userId: 'cust_stale_1',
        userName: 'Stale Ready Customer',
        items: const [
          OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 140),
        ],
        total: 185,
        type: OrderType.delivery,
        address: 'Banilad Town Centre',
        deliveryPoolOpen: false,
        driverId: 'other-session-uid',
        driverName: 'Driver User',
        status: OrderStatus.ready,
        payment: PaymentMethod.cash,
        createdAt: DateTime.now(),
      );

      final otherUidActive = Order(
        id: 'ORD-OTHER-ACT',
        userId: 'cust_other_act',
        userName: 'Active Other Session Customer',
        items: const [
          OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150),
        ],
        total: 195,
        type: OrderType.delivery,
        address: 'Cebu IT Park',
        deliveryPoolOpen: false,
        driverId: 'other-session-uid',
        driverName: 'Driver User',
        status: OrderStatus.outForDelivery,
        payment: PaymentMethod.cash,
        createdAt: DateTime.now(),
      );

      await tester.pumpWidget(
        createDriverTestWidget(orders: [otherUidActive, staleAssignedReady]),
      );
      await tester.pumpAndSettle();

      expect(find.text('ACTIVE DELIVERY IN PROGRESS'), findsOneWidget);
      expect(find.text('Active Other Session Customer'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Ready for Pickup & Delivery (1)'),
        200,
      );
      expect(find.text('Ready for Pickup & Delivery (1)'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('Stale Ready Customer'),
        200,
      );
      expect(find.text('Stale Ready Customer'), findsOneWidget);
    });
  });
}
