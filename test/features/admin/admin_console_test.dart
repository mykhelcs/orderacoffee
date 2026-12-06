import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/frontend/features/admin/admin_provider.dart';
import 'package:orderacoffee/frontend/features/admin/admin_screen.dart';
import 'package:orderacoffee/frontend/features/admin/widgets/order_details_modal.dart';
import 'package:orderacoffee/frontend/features/menu/menu_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';

class _FakeOrderRepository extends OrderRepository {
  String? assignedOrderId;
  String? assignedDriverId;

  @override
  Future<void> assignDriver(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    assignedOrderId = orderId;
    assignedDriverId = driverId;
  }
}

void main() {
  group('Admin Authentication & Provisioning Tests', () {
    test('Default admin email and UID constants are defined without hardcoded password', () {
      expect(AuthRepository.defaultAdminEmail, equals('admin@cafego.ph'));
      expect(AuthRepository.defaultAdminPassword, isEmpty);
      expect(AuthRepository.defaultAdminUid, equals('admin-master'));
    });

    test('Admin user profile role and permissions check', () {
      const admin = UserProfile(
        uid: AuthRepository.defaultAdminUid,
        name: 'Master Admin',
        email: AuthRepository.defaultAdminEmail,
        phone: '+63 917 000 0001',
        role: 'admin',
      );

      expect(admin.isAdmin, isTrue);
      expect(admin.isStaff, isTrue);
      expect(admin.isCustomer, isFalse);
    });
  });

  group('Admin Console Screen Widget Tests', () {
    final testMenuItems = [
      const MenuItem(
        id: 'item_spanish_latte',
        name: 'Spanish Latte',
        category: 'Hot Coffee',
        description: 'Espresso with condensed milk and steamed fresh milk.',
        basePrice: 170.0,
        isAvailable: true,
        isHidden: false,
      ),
      const MenuItem(
        id: 'item_cold_brew',
        name: 'Signature Cold Brew',
        category: 'Iced Coffee',
        description: 'Steeped for 18 hours for deep flavor.',
        basePrice: 160.0,
        isAvailable: false,
        isHidden: false,
      ),
    ];

    final List<Order> testOrders = [
      Order(
        id: 'ORD-9001',
        userId: 'customer_1',
        userName: 'Maria Santos',
        items: const [
          OrderItem(
            itemId: 'item_spanish_latte',
            name: 'Spanish Latte',
            unitPrice: 170.0,
            qty: 1,
          ),
        ],
        subtotal: 170.0,
        deliveryFee: 0.0,
        total: 170.0,
        type: OrderType.pickup,
        status: OrderStatus.received,
        payment: PaymentMethod.counter,
        paymentStatus: PaymentStatus.pending,
        createdAt: DateTime.now(),
      ),
    ];

    Widget createAdminTestWidget() {
      return ProviderScope(
        overrides: [
          menuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
          allMenuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
          liveQueueStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
          allOrdersStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: AdminScreen(),
          ),
        ),
      );
    }

    testWidgets('Renders Admin Header, Brand pill, and all 4 Segmented Tabs', (tester) async {
      await tester.pumpWidget(createAdminTestWidget());
      await tester.pumpAndSettle();

      // Top Admin Header
      expect(find.text('ADMIN CONSOLE'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
      expect(find.text('Paused'), findsNothing);

      // 4 Segmented Tabs
      expect(find.text('Orders'), findsOneWidget);
      expect(find.text('Catalog'), findsOneWidget);
      expect(find.text('Analytics'), findsOneWidget);
      expect(find.text('Staff/Users'), findsOneWidget);
    });

    testWidgets('Orders tab renders active order with customer name and suppresses UUID', (tester) async {
      await tester.pumpWidget(createAdminTestWidget());
      await tester.pumpAndSettle();

      // Check order shows only customer name and suppresses raw UUID
      expect(find.textContaining('Maria Santos'), findsOneWidget);
      expect(find.textContaining('ORD-9001'), findsNothing);

      // Check status chips
      expect(find.textContaining('All'), findsWidgets);
      expect(find.textContaining('Received'), findsWidgets);
    });

    testWidgets('Tapping order opens Order Details Modal', (tester) async {
      await tester.pumpWidget(createAdminTestWidget());
      await tester.pumpAndSettle();

      // Tap the order card
      await tester.tap(find.text('Maria Santos'));
      await tester.pumpAndSettle();

      // Modal should display customer name and items
      expect(find.text('Items Ordered (1)'), findsOneWidget);
      expect(find.text('1x Spanish Latte'), findsOneWidget);
      expect(find.text('Total Amount'), findsOneWidget);
    });

    testWidgets('Switching to Catalog tab renders menu products and Add Item button', (tester) async {
      await tester.pumpWidget(createAdminTestWidget());
      await tester.pumpAndSettle();

      // Tap "Catalog" tab
      await tester.tap(find.text('Catalog'));
      await tester.pumpAndSettle();

      // Check Add Item button and products
      expect(find.byKey(const Key('adminAddProductButton')), findsOneWidget);
      expect(find.text('Spanish Latte'), findsOneWidget);
      expect(find.text('Signature Cold Brew'), findsOneWidget);
      expect(find.text('In Stock'), findsOneWidget);
      expect(find.text('Sold Out'), findsOneWidget);

      // Tap Add Item button to open dialog
      await tester.tap(find.byKey(const Key('adminAddProductButton')));
      await tester.pumpAndSettle();

      expect(find.text('Add New Product'), findsOneWidget);
      expect(find.text('Upload Picture'), findsOneWidget);
      expect(find.text('Cancel'), findsOneWidget);

      // Dismiss dialog
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('Switching to Analytics tab renders Financial Overview cards and dashboard graphs', (tester) async {
      await tester.pumpWidget(createAdminTestWidget());
      await tester.pumpAndSettle();

      // Tap "Analytics" tab
      await tester.tap(find.text('Analytics'));
      await tester.pumpAndSettle();

      expect(find.text('Financial Overview'), findsOneWidget);
      expect(find.text('Weekly'), findsOneWidget);
      expect(find.text('Monthly'), findsOneWidget);
      expect(find.text('Annually'), findsOneWidget);
      expect(find.text('Weekly Revenue'), findsOneWidget);
      expect(find.text('Average Order Value'), findsOneWidget);
      expect(find.text('Active in Queue'), findsOneWidget);

      // Verify dashboard charts
      expect(find.text('Weekly Revenue & Demand'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Sales by Menu Category'), 100);
      expect(find.text('Sales by Menu Category'), findsOneWidget);

      await tester.scrollUntilVisible(find.text('Fulfillment Status Distribution'), 100);
      expect(find.text('Fulfillment Status Distribution'), findsOneWidget);
    });

    testWidgets('Switching to Staff/Users tab renders directory header and role dialog includes DRIVER', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            menuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            allMenuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            liveQueueStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
            allOrdersStreamProvider.overrideWith((ref) => Stream.value(testOrders)),
            allUsersStreamProvider.overrideWith((ref) => Stream.value(const [
                  UserProfile(
                    uid: 'user-1',
                    name: 'Juan Dela Cruz',
                    email: 'juan@cafego.ph',
                    phone: '+63 917 111 2222',
                    role: 'customer',
                  ),
                ])),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: AdminScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap "Staff/Users" tab
      await tester.tap(find.text('Staff/Users'));
      await tester.pumpAndSettle();

      expect(find.text('Accounts & Staff Directory'), findsOneWidget);
      expect(find.text('Juan Dela Cruz'), findsOneWidget);

      await tester.tap(find.byTooltip('Change role'));
      await tester.pumpAndSettle();

      expect(find.text('CUSTOMER'), findsWidgets);
      expect(find.text('STAFF'), findsOneWidget);
      expect(find.text('DRIVER'), findsOneWidget);
      expect(find.text('ADMIN'), findsOneWidget);
    });

    testWidgets('OrderDetailsModal omits manual Assign/Reassign driver and Advance GPS controls', (tester) async {
      final deliveryOrder = Order(
        id: 'ORD-DEL-1',
        userId: 'customer_1',
        userName: 'Maria Santos',
        items: const [
          OrderItem(
            itemId: 'item_spanish_latte',
            name: 'Spanish Latte',
            unitPrice: 170.0,
            qty: 1,
          ),
        ],
        subtotal: 170.0,
        deliveryFee: 50.0,
        total: 220.0,
        type: OrderType.delivery,
        status: OrderStatus.ready,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.pending,
        createdAt: DateTime.now(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(_FakeOrderRepository()),
            allUsersStreamProvider.overrideWith((ref) => Stream.value(const [])),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: OrderDetailsModal(order: deliveryOrder),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Assign'), findsNothing);
      expect(find.text('Reassign'), findsNothing);
      expect(find.text('Advance GPS'), findsNothing);
      expect(find.text('Advance Rider GPS'), findsNothing);
      expect(find.textContaining('Driver Dashboard'), findsOneWidget);
    });

    testWidgets('Orders and Analytics tabs reflect completed and cancelled orders', (tester) async {
      final now = DateTime.now();
      final mixedOrders = [
        Order(
          id: 'ORD-DONE-1',
          userId: 'cust_1',
          userName: 'Completed Customer',
          items: const [
            OrderItem(
              itemId: 'item_spanish_latte',
              name: 'Spanish Latte',
              unitPrice: 170.0,
              qty: 1,
            ),
          ],
          subtotal: 170.0,
          total: 170.0,
          type: OrderType.pickup,
          status: OrderStatus.completed,
          payment: PaymentMethod.gcash,
          paymentStatus: PaymentStatus.paid,
          createdAt: now,
          updatedAt: now,
        ),
        Order(
          id: 'ORD-CANC-1',
          userId: 'cust_2',
          userName: 'Cancelled Customer',
          items: const [
            OrderItem(
              itemId: 'item_cold_brew',
              name: 'Signature Cold Brew',
              unitPrice: 160.0,
              qty: 1,
            ),
          ],
          subtotal: 160.0,
          total: 160.0,
          type: OrderType.pickup,
          status: OrderStatus.cancelled,
          payment: PaymentMethod.counter,
          paymentStatus: PaymentStatus.unpaid,
          createdAt: now,
          updatedAt: now,
        ),
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            menuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            allMenuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            liveQueueStreamProvider.overrideWith((ref) => Stream.value(const [])),
            allOrdersStreamProvider.overrideWith((ref) => Stream.value(mixedOrders)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: AdminScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Completed Customer'), findsOneWidget);
      expect(find.text('Cancelled Customer'), findsOneWidget);
      expect(find.text('Completed (1)'), findsOneWidget);
      expect(find.text('Cancelled (1)'), findsOneWidget);

      await tester.tap(find.text('Analytics'));
      await tester.pumpAndSettle();

      expect(find.text('Completed / Cancelled'), findsOneWidget);
      expect(find.text('1 / 1'), findsOneWidget);
      expect(find.text('₱ 170'), findsWidgets);
    });

    testWidgets('Admin Order Details Modal shows Mark Payment Paid for unpaid order and updates Firestore', (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final orderRepo = OrderRepository(firestore: fakeFs);
      final orderId = await orderRepo.placeOrder(const OrderDraft(
        userId: 'cust_cash_1',
        userName: 'Pedro Penduko',
        userEmail: 'pedro@example.com',
        items: [
          OrderItem(
            itemId: 'item_spanish_latte',
            name: 'Spanish Latte',
            unitPrice: 170.0,
            qty: 1,
          ),
        ],
        type: OrderType.delivery,
        address: 'IT Park Cebu',
        payment: PaymentMethod.cash,
        subtotal: 170.0,
        deliveryFee: 45.0,
      ));
      final order = await orderRepo.getOrder(orderId);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            orderRepositoryProvider.overrideWithValue(orderRepo),
            allUsersStreamProvider.overrideWith((_) => Stream.value(const [])),
            singleOrderStreamProvider(orderId)
                .overrideWith((_) => Stream.value(order)),
          ],
          child: MaterialApp(
            home: Scaffold(body: OrderDetailsModal(order: order)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final markPaidBtn = find.text('Mark Payment Paid');
      expect(markPaidBtn, findsOneWidget);
      await tester.ensureVisible(markPaidBtn);
      await tester.tap(markPaidBtn);
      await tester.pumpAndSettle();

      final updated = await orderRepo.getOrder(orderId);
      expect(updated.paymentStatus, PaymentStatus.paid);
    });

    testWidgets('Admin enforces Out for delivery before Completed on delivery orders and avoids duplicate Mark Paid buttons', (tester) async {
      final readyDelivery = Order(
        id: 'ORD-ADM-DEL-1',
        userId: 'cust_d',
        userName: 'Delivery Customer',
        items: const [
          OrderItem(
            itemId: 'latte',
            name: 'Spanish Latte',
            unitPrice: 170.0,
            qty: 1,
          ),
        ],
        subtotal: 170.0,
        deliveryFee: 45.0,
        total: 215.0,
        type: OrderType.delivery,
        address: 'Cebu IT Park',
        status: OrderStatus.ready,
        payment: PaymentMethod.cash,
        paymentStatus: PaymentStatus.pending,
        createdAt: DateTime.now(),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            menuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            allMenuStreamProvider.overrideWith((ref) => Stream.value(testMenuItems)),
            liveQueueStreamProvider.overrideWith((ref) => Stream.value([readyDelivery])),
            allOrdersStreamProvider.overrideWith((ref) => Stream.value([readyDelivery])),
            allUsersStreamProvider.overrideWith((ref) => Stream.value(const [
                  UserProfile(
                    uid: 'drv-1',
                    name: 'Driver One',
                    email: 'driver@cafego.ph',
                    phone: '+63912345603',
                    role: 'driver',
                  ),
                ])),
          ],
          child: const MaterialApp(
            home: Scaffold(body: AdminScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Delivery in Ready offers fallback Mark as out for delivery (NOT Mark as completed)
      // and must NOT expose Advance Rider GPS on Admin side
      expect(find.text('Mark as out for delivery'), findsOneWidget);
      expect(find.text('Mark as completed'), findsNothing);
      expect(find.text('Advance Rider GPS'), findsNothing);

      // Open details modal -> only 1 Mark Payment Paid button, and no Advance GPS / Reassign
      await tester.tap(find.text('Delivery Customer'));
      await tester.pumpAndSettle();
      expect(find.text('Mark Payment Paid'), findsOneWidget);
      expect(find.text('Mark Payment as Paid'), findsNothing);
      expect(find.text('Advance GPS'), findsNothing);
      expect(find.text('Assign'), findsNothing);
      expect(find.text('Reassign'), findsNothing);
    });

    testWidgets('Orders tab paginates with 10 orders per page and switches pages cleanly', (tester) async {
      final manyOrders = List.generate(
        15,
        (i) => Order(
          id: 'ORD-PAGE-${i + 1}',
          userId: 'cust_$i',
          userName: 'Customer ${(i + 1).toString().padLeft(2, '0')}',
          items: const [
            OrderItem(
              itemId: 'latte',
              name: 'Latte',
              unitPrice: 130,
              qty: 1,
            ),
          ],
          total: 130,
          type: OrderType.pickup,
          status: OrderStatus.received,
          payment: PaymentMethod.cash,
          paymentStatus: PaymentStatus.paid,
          createdAt: DateTime(2026, 12, 4, 12, i),
        ),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            menuStreamProvider.overrideWith((_) => Stream.value(testMenuItems)),
            allMenuStreamProvider.overrideWith((_) => Stream.value(testMenuItems)),
            liveQueueStreamProvider.overrideWith((_) => Stream.value(manyOrders)),
            allOrdersStreamProvider.overrideWith((_) => Stream.value(manyOrders)),
          ],
          child: const MaterialApp(
            home: Scaffold(body: AdminScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Page 1 shows first 10 orders and hides order #11+
      expect(find.text('Customer 01'), findsOneWidget);
      expect(find.text('Customer 11'), findsNothing);
      expect(find.text('Showing 1–10 of 15 orders'), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('admin_orders_page_next')));
      await tester.tap(find.byKey(const Key('admin_orders_page_next')));
      await tester.pumpAndSettle();

      // Page 2 shows orders #11-#15
      expect(find.text('Customer 01'), findsNothing);
      expect(find.text('Customer 11'), findsOneWidget);
      expect(find.text('Showing 11–15 of 15 orders'), findsOneWidget);
    });

    testWidgets('AdminScreen renders without overflow on compact 320x640 viewport at 1.25x text scale', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            menuStreamProvider.overrideWith((_) => Stream.value(testMenuItems)),
            allMenuStreamProvider.overrideWith((_) => Stream.value(testMenuItems)),
            liveQueueStreamProvider.overrideWith((_) => Stream.value(testOrders)),
            allOrdersStreamProvider.overrideWith((_) => Stream.value(testOrders)),
            allUsersStreamProvider.overrideWith((_) => Stream.value(const [
                  UserProfile(
                    uid: 'u1',
                    name: 'Very Long Customer Directory Name Example',
                    email: 'verylongcustomeremail@cafego.ph',
                    phone: '+63 917 111 2222',
                    role: 'customer',
                  ),
                ])),
          ],
          child: const MediaQuery(
            data: MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(1.25),
            ),
            child: MaterialApp(home: AdminScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Catalog'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Staff/Users'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
