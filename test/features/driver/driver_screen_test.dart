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
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/driver/driver_provider.dart';
import 'package:orderacoffee/frontend/features/driver/driver_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';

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

      // Available Orders Pool shows ONLY ready orders, hiding preparing orders
      expect(find.text('Available Orders Pool (1)'), findsOneWidget);
      expect(find.text('Pia Wurtzbach'), findsOneWidget);
      expect(find.text('Hidden Preparing Order'), findsNothing);
      expect(find.text('+₱45 Fee'), findsOneWidget);
      expect(find.text('Accept Delivery'), findsOneWidget);
    });

    testWidgets('Tapping Accept Delivery switches to Active Delivery in progress', (tester) async {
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

      // Tap Accept Delivery
      await tester.tap(find.text('Accept Delivery'));
      await tester.pumpAndSettle();

      // Active view verification (order transitioned ready -> out_for_delivery)
      expect(find.text('ACTIVE DELIVERY IN PROGRESS'), findsOneWidget);
      expect(find.textContaining('Cebu IT Park Unit 401'), findsWidgets);
      expect(find.text('Call Customer'), findsOneWidget);
      expect(find.text('Advance GPS'), findsOneWidget);
      expect(find.textContaining('Complete & Collect'), findsOneWidget);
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
  });
}
