import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/loyalty_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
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
        'cancelling Stripe payment cancels unpaid order, keeps cart, and stays on Checkout',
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

    testWidgets('Pickup disables Cash and defaults to Card (Stripe)', (tester) async {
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
      expect(find.text('Card (Stripe)'), findsWidgets);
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
  });
}
