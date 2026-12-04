import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:mailer/mailer.dart';
import 'package:mailer/smtp_server.dart';
import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/loyalty_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/smtp_service.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/cart/cart_provider.dart';
import 'package:orderacoffee/frontend/features/checkout/checkout_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';

class _ThrowingOrderRepository extends OrderRepository {
  @override
  Future<String> placeOrder(OrderDraft draft, {String? orderId}) async {
    throw const ValidationFailure('Simulated backend checkout outage');
  }
}

class _SlowCountingOrderRepository extends OrderRepository {
  _SlowCountingOrderRepository({super.firestore});
  int callCount = 0;

  @override
  Future<String> placeOrder(OrderDraft draft, {String? orderId}) async {
    callCount++;
    await Future<void>.delayed(const Duration(milliseconds: 120));
    return super.placeOrder(draft, orderId: orderId);
  }
}

class _TestAuthNotifier extends AuthNotifier {
  _TestAuthNotifier(
    super.authRepo,
    super.userRepo, {
    required UserProfile initialProfile,
    super.loyaltyRepo,
  }) {
    state = AuthState(profile: initialProfile);
  }
}

void main() {
  group('CheckoutScreen Widget Tests', () {
    testWidgets('renders CheckoutScreen with Scaffold and Material ancestors', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );

      // Verify header and top-level segmented toggle (Pickup / Delivery)
      expect(find.text('Checkout'), findsOneWidget);
      expect(find.text('Pickup'), findsOneWidget);
      expect(find.text('To-Go'), findsOneWidget);
      expect(find.text('Dine-In'), findsOneWidget);
      expect(find.text('Delivery'), findsOneWidget);
      expect(find.byType(Scaffold), findsOneWidget);
    });

    testWidgets('tapping Dine-In inside Pickup renders table dropdown and serveware selector without table text input', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );

      await tester.tap(find.text('Dine-In'));
      await tester.pumpAndSettle();

      expect(find.byType(DropdownButton<String>), findsOneWidget);
      expect(find.text('Open Seating • Available'), findsOneWidget);
      expect(find.text('For Here (Mug / Glass)'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    });

    testWidgets('tapping Delivery renders alphanumeric address TextField', (tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );

      // Tap 'Delivery'
      await tester.tap(find.text('Delivery'));
      await tester.pumpAndSettle();

      // Check delivery address textfield is rendered with normal text keyboard
      expect(find.byType(TextField), findsOneWidget);
      final textField = tester.widget<TextField>(find.byType(TextField));
      expect(textField.keyboardType, TextInputType.text);
      expect(textField.textCapitalization, TextCapitalization.words);
    });

    test('OrderRepository resilient placeOrder succeeds and creates local order with progression', () async {
      final repo = OrderRepository();
      const draft = OrderDraft(
        userId: 'test-user',
        userName: 'Coffee Lover',
        items: [
          OrderItem(
            itemId: 'item-1',
            name: 'Spanish Latte',
            qty: 1,
            unitPrice: 140,
          ),
        ],
        type: OrderType.dineIn,
        tableNo: 'Dine-in (Open Seating)',
      );

      final orderId = await repo.placeOrder(draft);
      expect(orderId.startsWith('ORD-'), isTrue);

      final order = await repo.getOrder(orderId);
      expect(order.id, orderId);
      expect(order.status, OrderStatus.received);
      expect(order.tableNo, 'Dine-in (Open Seating)');
      expect(order.total, 140.0);
    });

    testWidgets('rolls back redeemed stamps and preserves cart when placeOrder fails', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final userRepo = UserRepository(firestore: fakeFs);
      final loyaltyRepo = LoyaltyRepository(firestore: fakeFs);
      final mockUser = MockUser(
        uid: 'cust-loyalty-1',
        email: 'maria@cafego.ph',
        displayName: 'Maria',
      );
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: fakeFs,
      );

      const userProfile = UserProfile(
        uid: 'cust-loyalty-1',
        name: 'Maria',
        email: 'maria@cafego.ph',
        phone: '+63 917 000 1111',
        role: 'customer',
        stamps: 8,
      );
      await userRepo.createProfile(userProfile);

      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'latte',
          name: 'Latte',
          category: 'Hot Coffee',
          description: 'Smooth',
          basePrice: 160.0,
        ),
        const CartCustomizations(),
        1,
      );

      final authNotifier = _TestAuthNotifier(
        authRepo,
        userRepo,
        initialProfile: userProfile,
        loyaltyRepo: loyaltyRepo,
      );

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(_ThrowingOrderRepository()),
          cartProvider.overrideWith((ref) => cartNotifier),
          authProvider.overrideWith((ref) => authNotifier),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Enable loyalty stamp redemption switch
      final loyaltySwitch = find.byType(Switch);
      await tester.ensureVisible(loyaltySwitch);
      await tester.tap(loyaltySwitch);
      await tester.pumpAndSettle();

      // Tap Place order (which fails via _ThrowingOrderRepository)
      final placeBtn = find.text('Place order');
      await tester.ensureVisible(placeBtn);
      await tester.tap(placeBtn);
      await tester.pumpAndSettle();

      // Stamps must NOT be lost, earnStamp must NOT be added, and cart must remain intact
      expect(container.read(authProvider).profile?.stamps, 8);
      final userDoc = await fakeFs.collection('users').doc(userProfile.uid).get();
      expect(userDoc.data()?['stamps'], 8);
      expect(container.read(cartProvider).lines.length, 1);
      expect(find.textContaining('Failed to place order'), findsOneWidget);
    });

    testWidgets('ignores duplicate Place order taps while an order submission is in flight', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = _SlowCountingOrderRepository(firestore: fakeFs);
      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'espresso',
          name: 'Espresso',
          category: 'Hot Coffee',
          description: 'Single shot',
          basePrice: 110.0,
        ),
        const CartCustomizations(),
        1,
      );

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(orderRepo),
          cartProvider.overrideWith((ref) => cartNotifier),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/checkout',
        routes: [
          GoRoute(path: '/checkout', builder: (_, __) => const CheckoutScreen()),
          GoRoute(
            path: '/order/:id',
            builder: (_, __) =>
                const Scaffold(body: Text('Order Tracking Screen')),
          ),
          GoRoute(
            path: '/order-receipt/:id',
            builder: (_, __) => const Scaffold(body: Text('Receipt Screen')),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap Place order twice before the async request resolves
      final placeBtn = find.byType(BrandButton);
      await tester.tap(placeBtn);
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      await tester.tap(placeBtn);
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();

      final authBtn = find.text('Authorize Payment Now');
      expect(authBtn, findsOneWidget);
      expect(find.text('Pay Later / Track Order (Pending)'), findsNothing);
      await tester.tap(authBtn);
      await tester.pumpAndSettle();

      expect(orderRepo.callCount, 1);
      expect(container.read(cartProvider).lines, isEmpty);
      expect(find.text('Order Tracking Screen'), findsOneWidget);
    });

    testWidgets(
        'cancelling online sandbox payment cancels unpaid order, keeps cart, and stays on Checkout',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'espresso',
          name: 'Espresso',
          category: 'Hot Coffee',
          description: 'Single shot',
          basePrice: 110.0,
        ),
        const CartCustomizations(),
        1,
      );

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(orderRepo),
          cartProvider.overrideWith((ref) => cartNotifier),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/checkout',
        routes: [
          GoRoute(path: '/checkout', builder: (_, __) => const CheckoutScreen()),
          GoRoute(
            path: '/order/:id',
            builder: (_, __) =>
                const Scaffold(body: Text('Order Tracking Screen')),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Place order'));
      await tester.pumpAndSettle();

      final cancelBtn = find.text('Cancel Payment & Return to Checkout');
      expect(cancelBtn, findsOneWidget);
      await tester.tap(cancelBtn);
      await tester.pumpAndSettle();

      expect(container.read(cartProvider).lines.length, 1);
      expect(find.text('Checkout'), findsOneWidget);
      expect(find.text('Order Tracking Screen'), findsNothing);
      final ordersSnap = await fakeFs.collection('orders').get();
      expect(ordersSnap.docs, isEmpty);
    });

    testWidgets('Pickup disables Cash and enables GCash, Maya, and Card without Stripe label', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cash (Online payment required)'), findsOneWidget);
      final cashChip = tester.widget<ChoiceChip>(
        find.ancestor(
          of: find.text('Cash (Online payment required)'),
          matching: find.byType(ChoiceChip),
        ),
      );
      expect(cashChip.onSelected, isNull);
      expect(find.textContaining('Stripe'), findsNothing);
      expect(find.text('GCash'), findsWidgets);
      expect(find.text('Maya'), findsOneWidget);
      expect(find.text('Card'), findsOneWidget);

      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();
      expect(find.text('Maya'), findsNWidgets(2));

      await tester.tap(find.text('Card'));
      await tester.pumpAndSettle();
      expect(find.text('Card'), findsNWidgets(2));
    });

    testWidgets('Paying with Maya on Pickup completes sandbox payment and stores paid order', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'espresso',
          name: 'Espresso',
          category: 'Hot Coffee',
          description: 'Single shot',
          basePrice: 110.0,
        ),
        const CartCustomizations(),
        1,
      );

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(orderRepo),
          cartProvider.overrideWith((ref) => cartNotifier),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/checkout',
        routes: [
          GoRoute(path: '/checkout', builder: (_, __) => const CheckoutScreen()),
          GoRoute(
            path: '/order/:id',
            builder: (_, __) =>
                const Scaffold(body: Text('Order Tracking Screen')),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Maya'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Place order'));
      await tester.pumpAndSettle();

      expect(find.text('Maya Payment'), findsOneWidget);
      expect(find.textContaining('Stripe'), findsNothing);
      await tester.tap(find.text('Authorize Payment Now'));
      await tester.pumpAndSettle();

      expect(find.text('Order Tracking Screen'), findsOneWidget);
      expect(container.read(cartProvider).lines, isEmpty);
      final ordersSnap = await fakeFs.collection('orders').get();
      expect(ordersSnap.docs.length, 1);
      expect(ordersSnap.docs.first.data()['payment'], 'maya');
      expect(ordersSnap.docs.first.data()['paymentStatus'], 'paid');
      expect(ordersSnap.docs.first.data()['paidAt'], isNotNull);
    });

    testWidgets('Delivery prompts with Location Settings shortcut when GPS service is off and still allows manual entry', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final gpsOffService = LocationService(
        isLocationServiceEnabledFn: () async => false,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            locationServiceProvider.overrideWithValue(gpsOffService),
          ],
          child: const MaterialApp(home: CheckoutScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delivery'));
      await tester.pumpAndSettle();

      expect(find.text('Device Location Is Off'), findsOneWidget);
      expect(find.text('Location Settings'), findsOneWidget);
      await tester.tap(find.text('Enter Manually'));
      await tester.pumpAndSettle();

      expect(find.text('Device Location Is Off'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
    });

    testWidgets('Delivery prompts with App Settings shortcut when permission is denied', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final deniedService = LocationService(
        isLocationServiceEnabledFn: () async => true,
        checkPermissionFn: () async => LocationPermission.denied,
        requestPermissionFn: () async => LocationPermission.denied,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            locationServiceProvider.overrideWithValue(deniedService),
          ],
          child: const MaterialApp(home: CheckoutScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delivery'));
      await tester.pumpAndSettle();

      expect(find.text('Location Permission Needed'), findsOneWidget);
      expect(find.text('App Settings'), findsOneWidget);
      await tester.tap(find.text('Enter Manually'));
      await tester.pumpAndSettle();
    });

    testWidgets('Delivery Call upon arrival shows synced read-only primary phone and validates optional backup field', (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final fakeFs = FakeFirebaseFirestore();
      final userRepo = UserRepository(firestore: fakeFs);
      final loyaltyRepo = LoyaltyRepository(firestore: fakeFs);
      final mockUser = MockUser(
        uid: 'cust-call-1',
        email: 'juan@cebu.ph',
        displayName: 'Juan Cebu',
      );
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(signedIn: true, mockUser: mockUser),
        firestore: fakeFs,
      );
      const profile = UserProfile(
        uid: 'cust-call-1',
        name: 'Juan Cebu',
        email: 'juan@cebu.ph',
        phone: '+63 917 555 1234',
        role: 'customer',
      );
      await userRepo.createProfile(profile);
      final authNotifier = _TestAuthNotifier(
        authRepo,
        userRepo,
        initialProfile: profile,
        loyaltyRepo: loyaltyRepo,
      );

      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith((ref) => authNotifier),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: CheckoutScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Delivery'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Call upon arrival'));
      await tester.tap(find.text('Call upon arrival'));
      await tester.pumpAndSettle();

      expect(find.text('Customer Information'), findsOneWidget);
      expect(find.text('Name: Juan Cebu'), findsOneWidget);
      expect(find.byKey(const Key('call_upon_arrival_primary_phone')),
          findsOneWidget);
      expect(find.text('+63 917 555 1234'), findsOneWidget);
      expect(
        find.text('Extra / Backup Number (Optional)'),
        findsOneWidget,
      );
      // Only 1 editable field inside dialog (optional backup PhilippinePhoneField)
      final dialogBackupField = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      );
      expect(dialogBackupField, findsOneWidget);

      // Invalid partial phone should block Confirm
      await tester.enterText(dialogBackupField, '91712');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a valid 10-digit number starting with 9'),
        findsOneWidget,
      );

      // Valid optional backup mobile saves cleanly
      await tester.enterText(dialogBackupField, '9181234567');
      await tester.tap(find.text('Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('Backup Phone: +63 918 123 4567'), findsOneWidget);
    });

    testWidgets(
        'Dine-In + Card blocks empty card fields, saves confirmed order to Firestore, shows in customer & staff streams, and sends receipt only after payment confirmation',
        (tester) async {
      tester.view.physicalSize = const Size(1080, 1920);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      ReceiptEmailService.clearSentHistory();
      final sentOrders = <String>[];
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final userRepo = UserRepository(firestore: fakeFs);
      const cust = UserProfile(
        uid: 'cust-dinein-card-1',
        name: 'Marco Santos',
        email: 'marco@cafego.ph',
        phone: '+63 917 555 0000',
        role: 'customer',
      );
      await userRepo.createProfile(cust);
      final authRepo = AuthRepository(
        auth: MockFirebaseAuth(
          signedIn: true,
          mockUser: MockUser(
            uid: cust.uid,
            email: cust.email,
            displayName: cust.name,
          ),
        ),
        firestore: fakeFs,
      );

      final cartNotifier = CartNotifier();
      cartNotifier.addLine(
        const MenuItem(
          id: 'mocha',
          name: 'Mocha',
          category: 'Hot Coffee',
          description: 'Rich chocolate espresso',
          basePrice: 150.0,
        ),
        const CartCustomizations(),
        1,
      );

      final container = ProviderContainer(
        overrides: [
          orderRepositoryProvider.overrideWithValue(orderRepo),
          cartProvider.overrideWith((ref) => cartNotifier),
          authProvider.overrideWith(
            (_) => _TestAuthNotifier(
              authRepo,
              userRepo,
              initialProfile: cust,
            ),
          ),
          receiptEmailServiceProvider.overrideWithValue(
            ReceiptEmailService(
              smtpService: SmtpService(
                username: 'cafego@gmail.com',
                password: 'apppassword123456',
                senderEmail: 'cafego@gmail.com',
                sendFunction: (Message msg, SmtpServer server) async {
                  sentOrders.add(msg.subject ?? '');
                  return SendReport(
                    msg,
                    DateTime.now(),
                    DateTime.now(),
                    DateTime.now(),
                  );
                },
              ),
              webhookUrlOverride: '',
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final router = GoRouter(
        initialLocation: '/checkout',
        routes: [
          GoRoute(path: '/checkout', builder: (_, __) => const CheckoutScreen()),
          GoRoute(
            path: '/order/:id',
            builder: (_, __) =>
                const Scaffold(body: Text('Order Tracking Screen')),
          ),
        ],
      );

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      // Switch to Dine-In and select Card
      await tester.tap(find.text('Dine-In'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Card'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Place order'));
      await tester.pumpAndSettle();

      expect(find.text('Card Payment'), findsOneWidget);

      // Attempt Authorize Payment Now with EMPTY card number / expiry / CVC
      await tester.tap(find.text('Authorize Payment Now'));
      await tester.pumpAndSettle();

      // Must block payment with clear validation error, stay pending, and send zero emails
      expect(find.text('Order Tracking Screen'), findsNothing);
      expect(find.textContaining('Enter'), findsOneWidget);
      var ordersSnap = await fakeFs.collection('orders').get();
      expect(ordersSnap.docs.length, 1);
      expect(ordersSnap.docs.first.data()['paymentStatus'], 'pending');
      expect(sentOrders, isEmpty);

      // Fill card inputs cleanly
      await tester.enterText(
        find.widgetWithText(TextField, 'Card Number (Visa / Mastercard)'),
        '4242424242424242',
      );
      await tester.enterText(find.widgetWithText(TextField, 'MM/YY'), '12/28');
      await tester.enterText(find.widgetWithText(TextField, 'CVC'), '123');
      await tester.pump();

      await tester.tap(find.text('Authorize Payment Now'));
      await tester.pumpAndSettle();

      expect(find.text('Order Tracking Screen'), findsOneWidget);
      expect(container.read(cartProvider).lines, isEmpty);

      // Verify Firestore doc has Dine-In + Card + Paid + table + branch
      ordersSnap = await fakeFs.collection('orders').get();
      expect(ordersSnap.docs.length, 1);
      final data = ordersSnap.docs.first.data();
      expect(data['userId'], cust.uid);
      expect(data['type'], 'dine-in');
      expect(data['payment'], 'card');
      expect(data['paymentStatus'], 'paid');
      expect(data['status'], 'received');
      expect(data['tableNo'], isNotEmpty);
      expect(data['branchId'], isNotEmpty);
      expect(data['paidAt'], isNotNull);

      // Verify both Customer active orders and Staff live queue show the order
      final orderDocId = ordersSnap.docs.first.id;
      final (custActive, staffQueue) = await tester.runAsync(() async {
        final active = await orderRepo
            .watchMyActiveOrders(cust.uid)
            .firstWhere((orders) => orders.any((o) => o.id == orderDocId))
            .timeout(const Duration(seconds: 5));
        final queue = await orderRepo
            .liveQueue()
            .firstWhere((orders) => orders.any((o) => o.id == orderDocId))
            .timeout(const Duration(seconds: 5));
        return (active, queue);
      }) as (List<Order>, List<Order>);
      expect(custActive.map((o) => o.id), contains(orderDocId));
      expect(staffQueue.map((o) => o.id), contains(orderDocId));
      expect(sentOrders.length, 1);
      expect(sentOrders.first, contains('PAID'));
    });

    testWidgets(
      'Delivery Checkout computes dynamic distance-based ETA, updates on address selection, and persists ETA snapshot to Firestore',
      (tester) async {
        tester.view.physicalSize = const Size(1080, 1920);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fakeFs = FakeFirebaseFirestore();
        final orderRepo = OrderRepository(firestore: fakeFs);
        final userRepo = UserRepository(firestore: fakeFs);
        const cust = UserProfile(
          uid: 'cust-eta-1',
          name: 'Ana Cebu',
          email: 'ana@cafego.ph',
          phone: '+63 917 888 9999',
          role: 'customer',
          addresses: [
            UserAddress(
              id: 'near',
              label: 'Nearby Office',
              line1: 'IT Park Tower 1',
              city: 'Cebu City',
              lat: 10.3310,
              lng: 123.9068,
            ),
            UserAddress(
              id: 'far',
              label: 'South Home',
              line1: 'Talisay South Road',
              city: 'Cebu City',
              lat: 10.2447,
              lng: 123.8494,
            ),
          ],
        );
        await userRepo.createProfile(cust);
        final authRepo = AuthRepository(
          auth: MockFirebaseAuth(
            signedIn: true,
            mockUser: MockUser(
              uid: cust.uid,
              email: cust.email,
              displayName: cust.name,
            ),
          ),
          firestore: fakeFs,
        );

        final cartNotifier = CartNotifier();
        cartNotifier.addLine(
          const MenuItem(
            id: 'latte',
            name: 'Latte',
            category: 'Hot Coffee',
            description: 'Smooth',
            basePrice: 130.0,
          ),
          const CartCustomizations(),
          2,
        );

        final container = ProviderContainer(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            cartProvider.overrideWith((ref) => cartNotifier),
            authProvider.overrideWith(
              (_) => _TestAuthNotifier(
                authRepo,
                userRepo,
                initialProfile: cust,
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final router = GoRouter(
          initialLocation: '/checkout',
          routes: [
            GoRoute(path: '/checkout', builder: (_, __) => const CheckoutScreen()),
            GoRoute(
              path: '/order/:id',
              builder: (_, __) =>
                  const Scaffold(body: Text('Order Tracking Screen')),
            ),
          ],
        );

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pumpAndSettle();

        // Pickup mode displays Estimated Prep Time
        expect(find.text('Estimated Prep Time'), findsOneWidget);
        expect(find.byKey(const Key('checkout_eta_value')), findsOneWidget);

        // Switch to Delivery
        await tester.tap(find.text('Delivery'));
        await tester.pumpAndSettle();
        expect(find.text('Estimated Delivery'), findsOneWidget);

        // Select Nearby Office saved address
        await tester.tap(find.textContaining('Nearby Office'));
        await tester.pumpAndSettle();
        final nearEtaLabel = tester
            .widget<Text>(find.byKey(const Key('checkout_eta_value')))
            .data!;

        // Select South Home saved address (farther)
        await tester.tap(find.textContaining('South Home'));
        await tester.pumpAndSettle();
        final farEtaLabel = tester
            .widget<Text>(find.byKey(const Key('checkout_eta_value')))
            .data!;

        int parseLeadingMins(String s) =>
            int.parse(RegExp(r'^(\d+)').firstMatch(s)!.group(1)!);
        expect(parseLeadingMins(farEtaLabel), greaterThan(parseLeadingMins(nearEtaLabel)));

        // Place COD Delivery order and confirm ETA snapshot fields persisted in Firestore
        final placeBtn = find.text('Place order');
        await tester.ensureVisible(placeBtn);
        await tester.tap(placeBtn);
        await tester.pumpAndSettle();

        expect(find.text('Order Tracking Screen'), findsOneWidget);
        final snap = await fakeFs.collection('orders').get();
        expect(snap.docs.length, 1);
        final data = snap.docs.first.data();
        expect(data['estimatedDistanceKm'], greaterThan(0));
        expect(data['estimatedPrepMinutes'], greaterThanOrEqualTo(5));
        expect(data['estimatedTravelMinutes'], greaterThan(0));
        expect(
          data['estimatedTotalMinutes'],
          (data['estimatedPrepMinutes'] as int) +
              (data['estimatedTravelMinutes'] as int),
        );
        expect(data['estimatedDeliveryAt'], isNotNull);
      },
    );
  });
}
