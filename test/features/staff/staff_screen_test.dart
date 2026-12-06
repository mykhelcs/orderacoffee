import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/features/staff/staff_screen.dart';

class _TestStaffAuthNotifier extends AuthNotifier {
  _TestStaffAuthNotifier(UserProfile profile)
      : super(AuthRepository(), UserRepository()) {
    state = AuthState(profile: profile);
  }
}

void main() {
  group('StaffScreen Kitchen KDS Widget Tests', () {
    final testOrders = [
      Order(
        id: 'ORD-KITCHEN-1',
        userId: 'cust_1',
        userName: 'Carlos Yulo',
        items: const [
          OrderItem(
            itemId: 'item_spanish_latte',
            name: 'Spanish Latte',
            unitPrice: 170.0,
            qty: 2,
            note: 'Extra hot please',
          ),
        ],
        subtotal: 340.0,
        deliveryFee: 0.0,
        total: 340.0,
        type: OrderType.dineIn,
        tableNo: '7',
        status: OrderStatus.received,
        payment: PaymentMethod.counter,
        paymentStatus: PaymentStatus.unpaid,
        createdAt: DateTime.now().subtract(const Duration(minutes: 3)),
      ),
      Order(
        id: 'ORD-KITCHEN-2',
        userId: 'cust_2',
        userName: 'EJ Obiena',
        items: const [
          OrderItem(
            itemId: 'item_cold_brew',
            name: 'Signature Cold Brew',
            unitPrice: 160.0,
            qty: 1,
          ),
        ],
        subtotal: 160.0,
        deliveryFee: 45.0,
        total: 205.0,
        type: OrderType.delivery,
        address: 'Olympic Village Tower 2',
        status: OrderStatus.preparing,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.unpaid,
        createdAt: DateTime.now().subtract(const Duration(minutes: 8)),
      ),
    ];

    Widget createStaffTestWidget() {
      return ProviderScope(
        overrides: [
          liveQueueStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
          cancelledOrdersStreamProvider.overrideWith((ref) => Stream.value(const [])),
          allOrdersStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
        ],
        child: const MaterialApp(
          home: StaffScreen(),
        ),
      );
    }

    testWidgets('Renders Staff KDS Header, live queue tickets, prep timers, and table numbers', (tester) async {
      await tester.pumpWidget(createStaffTestWidget());
      await tester.pumpAndSettle();

      // Header verification
      expect(find.text('KITCHEN QUEUE (KDS)'), findsOneWidget);

      // Status Pills
      expect(find.text('Received'), findsWidgets);
      expect(find.text('Preparing'), findsWidgets);
      expect(find.text('All Queue'), findsOneWidget);

      // Orders rendered FIFO
      expect(find.text('Carlos Yulo'), findsOneWidget);
      expect(find.text('EJ Obiena'), findsOneWidget);
      expect(find.textContaining('Table 7'), findsOneWidget);
      expect(find.textContaining('Note: Extra hot please'), findsOneWidget);

      // Contextual action buttons
      expect(find.text('Start Preparing'), findsOneWidget);
      expect(find.text('Mark as Ready'), findsOneWidget);
      expect(find.text('Receive Cash'), findsWidgets);
      expect(
        find.text('Awaiting Payment — Confirm payment before preparing'),
        findsOneWidget,
      );

      // Tapping Start Preparing on unpaid order warns and does not start preparing
      await tester.ensureVisible(find.text('Start Preparing'));
      await tester.tap(find.text('Start Preparing'));
      await tester.pump();
      expect(
        find.textContaining('Cannot prepare unpaid order'),
        findsOneWidget,
      );
    });

    testWidgets('Tapping Receive Cash opens Cashier Drawer with change calculator for in-store order (delivery COD hidden)', (tester) async {
      await tester.pumpWidget(createStaffTestWidget());
      await tester.pumpAndSettle();

      // Delivery COD order (EJ Obiena) must NOT have Receive Cash; only Dine-In order (Carlos Yulo, ₱340) shows it
      expect(find.text('Receive Cash'), findsOneWidget);
      await tester.ensureVisible(find.text('Receive Cash'));
      await tester.tap(find.text('Receive Cash'));
      await tester.pumpAndSettle();

      // Drawer modal open
      expect(find.text('Cash Register / Payment'), findsOneWidget);
      expect(find.text('Total Amount Due'), findsOneWidget);

      // Enter 500 in Cash Tendered field
      await tester.enterText(find.byType(TextField), '500');
      await tester.pumpAndSettle();

      // Change: ₱500 - ₱340 = ₱160
      expect(find.textContaining('160'), findsOneWidget);
      expect(find.text('Confirm Cash Receipt'), findsOneWidget);
    });

    testWidgets('Ready Delivery order shows Awaiting Rider Pickup instead of Handed Off, while Received order shows Cancel', (tester) async {
      final deliveryReady = Order(
        id: 'ORD-READY-DELIV',
        userId: 'cust_3',
        userName: 'Alex Rivera',
        items: const [
          OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 170),
        ],
        total: 215,
        type: OrderType.delivery,
        address: 'Cebu Business Park',
        status: OrderStatus.ready,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
        createdAt: DateTime.now().subtract(const Duration(minutes: 6)),
      );
      final receivedOrder = Order(
        id: 'ORD-REC-1',
        userId: 'cust_4',
        userName: 'Nina Cruz',
        items: const [
          OrderItem(itemId: 'esp', name: 'Espresso', qty: 1, unitPrice: 110),
        ],
        total: 110,
        type: OrderType.pickup,
        status: OrderStatus.received,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.pending,
        createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveQueueStreamProvider.overrideWith(
              (ref) => Stream.value([deliveryReady, receivedOrder]),
            ),
            cancelledOrdersStreamProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            allOrdersStreamProvider.overrideWith(
              (ref) => Stream.value([deliveryReady, receivedOrder]),
            ),
          ],
          child: const MaterialApp(home: StaffScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Awaiting Rider Pickup'), findsOneWidget);
      expect(find.text('Mark as Handed Off'), findsNothing);
      expect(find.text('Cancel'), findsOneWidget);
    });

    testWidgets('Renders compact mobile viewport (360x640, 1.25x text scale) without RenderFlex overflow and allows COD Delivery prep', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final overflowErrors = <FlutterErrorDetails>[];
      final originalOnError = FlutterError.onError;
      FlutterError.onError = (details) {
        if (details.exceptionAsString().contains('RenderFlex overflowed')) {
          overflowErrors.add(details);
        }
        originalOnError?.call(details);
      };
      addTearDown(() => FlutterError.onError = originalOnError);

      final codDeliveryReceived = Order(
        id: 'ORD-COD-1',
        userId: 'cust_cod',
        userName: 'Maria Concepcion Dela Cruz',
        items: const [
          OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 2, unitPrice: 170),
        ],
        total: 385,
        type: OrderType.delivery,
        address: 'Avida Towers Riala Cebu',
        status: OrderStatus.received,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.pending,
        createdAt: DateTime.now().subtract(const Duration(minutes: 2)),
      );
      final dineInUnpaid = Order(
        id: 'ORD-DINE-1',
        userId: 'cust_dine',
        userName: 'Pedro Penduko',
        items: const [
          OrderItem(itemId: 'esp', name: 'Espresso', qty: 1, unitPrice: 110),
        ],
        total: 110,
        type: OrderType.dineIn,
        tableNo: 'Bar Counter',
        status: OrderStatus.received,
        payment: PaymentMethod.counter,
        paymentStatus: PaymentStatus.unpaid,
        createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            liveQueueStreamProvider.overrideWith(
              (ref) => Stream.value([codDeliveryReceived, dineInUnpaid]),
            ),
            allOrdersStreamProvider.overrideWith(
              (ref) => Stream.value([codDeliveryReceived, dineInUnpaid]),
            ),
          ],
          child: MaterialApp(
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(1.25),
              ),
              child: child!,
            ),
            home: const StaffScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Tables modal too to ensure no modal header/row overflow
      await tester.tap(find.text('Tables'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close_rounded));
      await tester.pumpAndSettle();

      expect(overflowErrors, isEmpty);
      expect(find.textContaining('Collect ₱ 385 on delivery'), findsOneWidget);

      // Scroll down to second ticket (dineInUnpaid) to verify zero overflow and prep lock banner
      await tester.drag(find.byType(ListView), const Offset(0, -350));
      await tester.pumpAndSettle();
      expect(overflowErrors, isEmpty);
      expect(
        find.text('Awaiting Payment — Confirm payment before preparing'),
        findsOneWidget,
      );
    });

    testWidgets(
        'Staff Cancelled tab lists cancelled orders, requires cancel reason, refunds paid Card order, and notifies roles',
        (tester) async {
      NotificationRepository.clearLocalNotificationsForTesting();
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final notifRepo = NotificationRepository(firestore: fakeFs);
      const staffUser = UserProfile(
        uid: 'staff_kds_1',
        name: 'Barista Carlo',
        email: 'carlo@cafego.ph',
        phone: '+63 918 111 2222',
        role: 'staff',
      );

      final paidOrderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_card_1',
        userName: 'Ana Lopez',
        items: [
          OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 145),
        ],
        subtotal: 145,
        deliveryFee: 45,
        type: OrderType.delivery,
        address: 'IT Park Cebu',
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
      ));
      await orderRepo.advanceStatus(paidOrderId, OrderStatus.preparing);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((_) => _TestStaffAuthNotifier(staffUser)),
            orderRepositoryProvider.overrideWithValue(orderRepo),
            notificationEventRepositoryProvider.overrideWithValue(notifRepo),
          ],
          child: const MaterialApp(home: StaffScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Paid Preparing delivery order shows Cancel button on Staff KDS
      await tester.ensureVisible(find.text('Cancel'));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      // Trying to confirm without a reason shows validation error
      await tester.tap(find.text('Cancel Order'));
      await tester.pumpAndSettle();
      expect(find.text('Please provide a cancellation reason.'), findsOneWidget);
      expect(find.textContaining('refund of ₱ 190'), findsOneWidget);

      // Select reason and confirm cancellation
      await tester.tap(find.text('Out of ingredients'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel Order'));
      await tester.pumpAndSettle();

      // Verify Cancelled tab pill shows 1 order with reason & refunded badge
      await tester.tap(find.text('Cancelled'));
      await tester.pumpAndSettle();

      expect(find.text('Ana Lopez'), findsOneWidget);
      expect(find.textContaining('Out of ingredients'), findsOneWidget);
      expect(find.textContaining('Refunded ₱ 190'), findsOneWidget);

      final doc = await fakeFs.collection('orders').doc(paidOrderId).get();
      expect(doc.data()?['status'], 'cancelled');
      expect(doc.data()?['paymentStatus'], 'refunded');
      expect(doc.data()?['refundStatus'], 'refunded');
    });
  });
}
