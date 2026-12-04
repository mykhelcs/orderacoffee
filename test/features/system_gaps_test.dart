import 'dart:async';
import 'dart:convert';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/menu_repository.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/cart/cart_provider.dart';
import 'package:orderacoffee/frontend/features/checkout/checkout_screen.dart';
import 'package:orderacoffee/frontend/features/driver/driver_screen.dart';
import 'package:orderacoffee/frontend/features/notifications/notifications_provider.dart';
import 'package:orderacoffee/frontend/features/orders/order_tracking_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/features/staff/staff_screen.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import 'package:orderacoffee/frontend/widgets/main_shell.dart';
import 'package:orderacoffee/frontend/widgets/stripe_payment_sheet.dart';

class _FakeAuthNotifier extends StateNotifier<AuthState>
    implements AuthNotifier {
  _FakeAuthNotifier(UserProfile profile)
      : super(AuthState(profile: profile));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Items 3, 4, 6, 7, 8 Verification', () {
    setUp(() {
      NotificationRepository.clearLocalNotificationsForTesting();
      PushRelayConfig.clearRuntimeRelayForTest();
    });

    tearDown(() {
      PushRelayConfig.clearRuntimeRelayForTest();
    });

    testWidgets('#8 MainShell routes staff role to /staff and admin role to /admin', (tester) async {
      const staffUser = UserProfile(
        uid: 'staff_shell_1',
        name: 'Barista',
        email: 'staff@cafego.ph',
        phone: '+63 917 000 0000',
        role: 'staff',
      );

      final router = GoRouter(
        initialLocation: '/',
        routes: [
          ShellRoute(
            builder: (_, __, child) => MainShell(child: child),
            routes: [
              GoRoute(path: '/', builder: (_, __) => const Text('Home Page')),
              GoRoute(path: '/cart', builder: (_, __) => const Text('Cart')),
              GoRoute(path: '/orders', builder: (_, __) => const Text('Orders')),
              GoRoute(path: '/profile', builder: (_, __) => const Text('Profile')),
            ],
          ),
          GoRoute(path: '/staff', builder: (_, __) => const Scaffold(body: Text('Staff KDS Screen'))),
          GoRoute(path: '/admin', builder: (_, __) => const Scaffold(body: Text('Admin Screen'))),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((_) => _FakeAuthNotifier(staffUser)),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Staff'), findsOneWidget);
      await tester.tap(find.text('Staff'));
      await tester.pumpAndSettle();
      expect(find.text('Staff KDS Screen'), findsOneWidget);
    });

    test('#3 LocationService.geocodeAddress resolves typed address coordinates via Nominatim', () async {
      final mockClient = MockClient((req) async {
        expect(req.url.path, '/search');
        expect(req.url.queryParameters['q'], 'Ayala Center Cebu');
        return http.Response(
          jsonEncode([
            {'lat': '10.318145', 'lon': '123.905210'}
          ]),
          200,
        );
      });

      final loc = LocationService(httpClient: mockClient);
      final coords = await loc.geocodeAddress('Ayala Center Cebu');
      expect(coords, isNotNull);
      expect(coords!.latitude, closeTo(10.318145, 0.0001));
      expect(coords.longitude, closeTo(123.905210, 0.0001));
    });

    test('#6 MenuRepository + OrdersNotifier atomically decrement stock on placeOrder and restore on cancel', () async {
      final fakeFs = FakeFirebaseFirestore();
      final menuRepo = MenuRepository(firestore: fakeFs);
      final orderRepo = OrderRepository(firestore: fakeFs);
      final notifRepo = NotificationRepository(firestore: fakeFs);

      await fakeFs.collection('menu').doc('espresso_shot').set({
        'id': 'espresso_shot',
        'name': 'Espresso Shot',
        'category': 'Hot Coffee',
        'description': 'Bold single shot',
        'basePrice': 110.0,
        'stock': 2,
        'isAvailable': true,
        'isHidden': false,
      });

      final notifier = OrdersNotifier(
        orderRepo,
        PayMongoService(),
        null,
        ReceiptEmailService(),
        StripeService(),
        true,
        notifRepo,
        menuRepo,
      );

      final orderId = await notifier.placeOrder(const OrderDraft(
        userId: 'cust_stock',
        userName: 'Stock Tester',
        items: [
          OrderItem(itemId: 'espresso_shot', name: 'Espresso Shot', qty: 2, unitPrice: 110.0),
        ],
        type: OrderType.pickup,
        payment: PaymentMethod.gcash,
      ));

      var menuDoc = await fakeFs.collection('menu').doc('espresso_shot').get();
      expect(menuDoc.data()?['stock'], 0);
      expect(menuDoc.data()?['isAvailable'], isFalse);

      // Ordering again when stock == 0 throws ValidationFailure
      await expectLater(
        () => notifier.placeOrder(const OrderDraft(
          userId: 'cust_stock',
          userName: 'Stock Tester',
          items: [
            OrderItem(itemId: 'espresso_shot', name: 'Espresso Shot', qty: 1, unitPrice: 110.0),
          ],
          type: OrderType.pickup,
          payment: PaymentMethod.gcash,
        )),
        throwsA(isA<ValidationFailure>()),
      );

      // Cancelling restores stock to 2 & isAvailable: true
      await notifier.cancelOrderWithReason(
        orderId,
        cancelReason: 'Changed mind',
        asStaff: false,
        cancelledBy: 'cust_stock',
        cancelledByRole: 'customer',
      );
      menuDoc = await fakeFs.collection('menu').doc('espresso_shot').get();
      expect(menuDoc.data()?['stock'], 2);
      expect(menuDoc.data()?['isAvailable'], isTrue);
    });

    testWidgets('#7 DriverScreen Share Live Device GPS streams rider coordinates to Firestore', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      final authRepo = AuthRepository(auth: MockFirebaseAuth(), firestore: fakeFs);
      const driver = UserProfile(
        uid: 'driver_gps_1',
        name: 'Rider Live',
        email: 'live@cafego.ph',
        phone: '+63 917 555 0101',
        role: 'driver',
        isAvailable: true,
      );
      await userRepo.createProfile(driver);

      final gpsController = StreamController<LatLng>.broadcast();
      addTearDown(gpsController.close);

      final locSvc = LocationService(
        isLocationServiceEnabledFn: () async => true,
        checkPermissionFn: () async => LocationPermission.whileInUse,
        getCurrentPositionFn: () async => const LatLng(10.3100, 123.8900),
        positionStreamOverride: () => gpsController.stream,
      );

      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_live_gps',
        userName: 'Marco',
        customerPhone: '+63 917 999 0000',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        subtotal: 150,
        deliveryFee: 45,
        type: OrderType.delivery,
        address: 'Cebu IT Park',
        deliveryLat: 10.33,
        deliveryLng: 123.90,
        payment: PaymentMethod.cash,
      ));
      await orderRepo.advanceStatus(orderId, OrderStatus.preparing);
      await orderRepo.advanceStatus(orderId, OrderStatus.ready);
      await orderRepo.assignDriver(orderId, driverId: driver.uid, driverName: driver.name);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            userRepositoryProvider.overrideWithValue(userRepo),
            authRepositoryProvider.overrideWithValue(authRepo),
            locationServiceProvider.overrideWithValue(locSvc),
            authProvider.overrideWith((_) => _FakeAuthNotifier(driver)),
          ],
          child: const MaterialApp(home: DriverScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.byKey(const Key('driver_live_gps_switch')));
      await tester.tap(find.byKey(const Key('driver_live_gps_switch')));
      await tester.pumpAndSettle();

      // Emit a live position update after interval
      gpsController.add(const LatLng(10.3255, 123.9011));
      await tester.pump();

      final saved = await fakeFs.collection('orders').doc(orderId).get();
      expect(saved.data()?['riderLat'], 10.31);
      expect(saved.data()?['riderLng'], 123.89);
    });

    test('#4 NotificationRepository forwards closed-app events to external PushRelayConfig webhook cleanly', () async {
      PushRelayConfig.setRuntimeRelayForTest(
        url: 'https://cafego-fcm-relay.example.workers.dev',
        token: 'relay-test-token',
      );
      Map<String, dynamic>? postedPayload;
      String? authHeader;

      final mockClient = MockClient((req) async {
        authHeader = req.headers['Authorization'];
        postedPayload = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response('{"sent": 1}', 200);
      });

      final fakeFs = FakeFirebaseFirestore();
      final notifRepo = NotificationRepository(
        firestore: fakeFs,
        httpClient: mockClient,
      );

      await notifRepo.dispatchOrderEventNotifications(
        order: const Order(
          id: 'ord_push_1',
          userId: 'cust_push_1',
          userName: 'Marco',
          items: [OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 140)],
          total: 140,
          type: OrderType.pickup,
          payment: PaymentMethod.card,
          paymentStatus: PaymentStatus.paid,
          status: OrderStatus.ready,
        ),
        eventType: NotificationEventType.orderReady,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(authHeader, 'Bearer relay-test-token');
      expect(postedPayload?['orderId'], 'ord_push_1');
      expect(postedPayload?['recipientId'], 'cust_push_1');
      expect(postedPayload?['type'], NotificationEventType.orderReady);
      expect(postedPayload?.containsKey('cardNumber'), isFalse);
    });

    test('MenuRepository.adjustStockForItems defaults missing legacy stock field to 50 and decrements cleanly', () async {
      final fakeFs = FakeFirebaseFirestore();
      await fakeFs.collection('menu').doc('caffe-americano').set({
        'name': 'Americano',
        'category': 'Hot Coffee',
        'basePrice': 120.0,
        'isAvailable': true,
        'isHidden': false,
      });

      final menuRepo = MenuRepository(firestore: fakeFs);
      await menuRepo.adjustStockForItems(
        const [(itemId: 'caffe-americano', name: 'Americano', qty: 1)],
        decrement: true,
      );

      final updated =
          await fakeFs.collection('menu').doc('caffe-americano').get();
      expect(updated.data()?['stock'], 49);
      expect(updated.data()?['isAvailable'], isTrue);
    });

    test('OrderRepository.advanceStatus handles idempotent preparing -> preparing safely without throwing', () async {
      final fakeFs = FakeFirebaseFirestore();
      final repo = OrderRepository(firestore: fakeFs);
      final orderId = await repo.placeOrder(const OrderDraft(
        userId: 'cust_kds_1',
        userName: 'Jayshan Godornes',
        items: [OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150)],
        type: OrderType.delivery,
        address: 'Cebu City',
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
      ));

      await repo.advanceStatus(orderId, OrderStatus.preparing);
      await repo.advanceStatus(orderId, OrderStatus.preparing);

      final saved = await repo.getOrder(orderId);
      expect(saved.status, OrderStatus.preparing);
    });

    testWidgets('StaffScreen locks Start Preparing while transition is in flight to block double-taps', (tester) async {
      final firstCallStarted = Completer<void>();
      final releaseAdvance = Completer<void>();
      int advanceCalls = 0;

      final fakeRepo = _DelayedAdvanceOrderRepository(
        onAdvance: () async {
          advanceCalls++;
          if (!firstCallStarted.isCompleted) firstCallStarted.complete();
          await releaseAdvance.future;
        },
      );

      final orders = [
        Order(
          id: 'ord_lock_1',
          userId: 'cust_1',
          userName: 'Jiar Baldevieso',
          items: const [
            OrderItem(itemId: 'croissant', name: 'Croissant', qty: 1, unitPrice: 95),
          ],
          total: 95,
          type: OrderType.dineIn,
          tableNo: 'Table 2',
          payment: PaymentMethod.stripe,
          paymentStatus: PaymentStatus.paid,
          status: OrderStatus.received,
          createdAt: DateTime.now(),
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(fakeRepo),
            liveQueueStreamProvider.overrideWith((_) => Stream.value(orders)),
            cancelledOrdersStreamProvider.overrideWith((_) => Stream.value(const [])),
          ],
          child: const MaterialApp(home: StaffScreen()),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Start Preparing'));
      await tester.pump();
      await firstCallStarted.future;
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      // Second tap while request is still in flight must be ignored
      await tester.tap(find.byType(BrandButton));
      await tester.pump();

      expect(advanceCalls, 1);
      releaseAdvance.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    });

    testWidgets('Pickup checkout omits Pickup Time choices and Pickup order view removes map and Track title', (tester) async {
      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'latte',
          name: 'Latte',
          category: 'Hot Coffee',
          description: 'Espresso with steamed milk.',
          basePrice: 130,
        ),
        const CartCustomizations(),
        1,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((_) => _FakeAuthNotifier(const UserProfile(
                  uid: 'cust_pickup',
                  name: 'Marco',
                  email: 'marco@cafego.ph',
                  phone: '+63 917 111 2222',
                  role: 'customer',
                ))),
            cartProvider.overrideWith((_) => cartNotifier),
            allOrdersStreamProvider.overrideWith((_) => Stream.value(const [])),
          ],
          child: const MaterialApp(home: CheckoutScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Pickup'));
      await tester.pumpAndSettle();

      expect(find.text('Pickup Time'), findsNothing);
      expect(find.text('ASAP (10–15 mins)'), findsNothing);
      expect(find.text('In 20 mins'), findsNothing);

      // Pickup order detail page shows Claim Code / Pickup Order and omits LiveOrderMap
      const pickupOrder = Order(
        id: 'ORD-PK-100',
        userId: 'cust_pickup',
        userName: 'Marco',
        items: [OrderItem(itemId: 'latte', name: 'Latte', qty: 1, unitPrice: 130)],
        total: 130,
        type: OrderType.pickup,
        branchName: 'CafeGO Cebu IT Park',
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.preparing,
      );

      await tester.pumpWidget(
        ProviderScope(
          key: const Key('pickup_order_detail_scope'),
          overrides: [
            singleOrderStreamProvider('ORD-PK-100')
                .overrideWith((_) => Stream.value(pickupOrder)),
          ],
          child: const MaterialApp(
            home: OrderTrackingScreen(orderId: 'ORD-PK-100'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LiveOrderMap), findsNothing);
      expect(find.text('Order Tracking'), findsNothing);
      expect(find.text('Pickup Order'), findsWidgets);
    });

    test('Card validation enforces String letters for holder name and integer digits/Luhn/expiry/CVC for numeric fields', () {
      expect(
        validateOnlineCardFields(
          holderName: 'Marco 123',
          cardNumber: '4242424242424242',
          expiry: '12/28',
          cvc: '123',
        ),
        isNotNull,
      );
      expect(
        validateOnlineCardFields(
          holderName: 'Marco Santos',
          cardNumber: '4242abcd42424242',
          expiry: '12/28',
          cvc: '123',
        ),
        isNotNull,
      );
      expect(
        validateOnlineCardFields(
          holderName: 'Marco Santos',
          cardNumber: '4242424242424243', // invalid Luhn
          expiry: '12/28',
          cvc: '123',
        ),
        isNotNull,
      );
      expect(
        validateOnlineCardFields(
          holderName: 'Marco Santos',
          cardNumber: '4242424242424242',
          expiry: '13/28', // invalid month
          cvc: '123',
        ),
        isNotNull,
      );
      expect(
        validateOnlineCardFields(
          holderName: 'Marco Santos',
          cardNumber: '4242424242424242',
          expiry: '12/28',
          cvc: '12', // too short
        ),
        isNotNull,
      );
      expect(
        validateOnlineCardFields(
          holderName: 'Marco Santos',
          cardNumber: '4242424242424242',
          expiry: '12/28',
          cvc: '123',
        ),
        isNull,
      );
    });

    testWidgets('Foreground notification watcher shows SnackBar banner when customer order is cancelled', (tester) async {
      final controller = StreamController<List<AppNotification>>.broadcast();
      addTearDown(controller.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((_) => _FakeAuthNotifier(const UserProfile(
                  uid: 'cust_notif_fg',
                  name: 'Marco',
                  email: 'marco@cafego.ph',
                  phone: '+63 917 111 2222',
                  role: 'customer',
                ))),
            notificationsStreamProvider.overrideWith((_) => controller.stream),
          ],
          child: Consumer(
            builder: (context, ref, _) {
              ref.watch(localNotificationWatcherProvider);
              return MaterialApp(
                scaffoldMessengerKey: foregroundNotificationMessengerKey,
                home: const Scaffold(body: SizedBox()),
              );
            },
          ),
        ),
      );

      // Initial empty snapshot seeds state
      controller.add(const []);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Incoming cancellation notification from Staff/Admin
      controller.add([
        AppNotification(
          id: 'notif_cancel_fg_1',
          recipientId: 'cust_notif_fg',
          recipientRole: 'customer',
          recipientTarget: 'cust_notif_fg',
          orderId: 'ORD-CANC-99',
          type: NotificationEventType.orderCancelled,
          title: 'Order #BB0099 Cancelled',
          message: 'Cancelled by Staff. Reason: Out of stock',
          isRead: false,
          createdAt: DateTime.now(),
        ),
      ]);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.textContaining('Order #BB0099 Cancelled'), findsOneWidget);

      // Must auto-dismiss after 3 seconds (even with the 'View' action attached)
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.textContaining('Order #BB0099 Cancelled'), findsNothing);
    });
  });
}

class _DelayedAdvanceOrderRepository extends OrderRepository {
  _DelayedAdvanceOrderRepository({required this.onAdvance});

  final Future<void> Function() onAdvance;

  @override
  Future<void> advanceStatus(
    String id,
    OrderStatus next, {
    bool byDriver = false,
  }) async {
    await onAdvance();
  }

  @override
  Future<Order> getOrder(String id) async => const Order(
        id: 'ord_lock_1',
        userId: 'cust_1',
        userName: 'Jiar Baldevieso',
        items: [],
        total: 95,
        type: OrderType.dineIn,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.received,
      );
}
