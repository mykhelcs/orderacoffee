import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/auth_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/menu/menu_provider.dart';
import 'package:orderacoffee/frontend/features/orders/order_history_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/widgets/order_card.dart';

class _FixedAuthNotifier extends AuthNotifier {
  _FixedAuthNotifier() : super(AuthRepository(), UserRepository()) {
    state = const AuthState(
      profile: UserProfile(
        uid: 'preview-cust-multi-1',
        name: 'Marco',
        email: 'marco@cafego.ph',
        phone: '+63 917 111 2222',
        role: 'customer',
      ),
    );
  }
}

void main() {
  testWidgets(
      'OrderHistoryScreen shows multiple active + past orders newest-first with filters and distinct title/ID typography',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final olderActive = Order(
      id: 'abc0001',
      userId: 'preview-cust-multi-1',
      userName: 'Marco',
      items: const [
        OrderItem(
            itemId: 'esp', name: 'Americano', qty: 1, unitPrice: 110.0),
      ],
      total: 110.0,
      type: OrderType.pickup,
      payment: PaymentMethod.stripe,
      paymentStatus: PaymentStatus.paid,
      status: OrderStatus.preparing,
      createdAt: DateTime(2026, 11, 30, 9, 0),
    );
    final newerActive = Order(
      id: 'xyz0002',
      userId: 'preview-cust-multi-1',
      userName: 'Marco',
      items: const [
        OrderItem(
            itemId: 'lat', name: 'Spanish Latte', qty: 1, unitPrice: 150.0),
      ],
      total: 150.0,
      type: OrderType.delivery,
      address: 'Cebu IT Park',
      payment: PaymentMethod.cash,
      paymentStatus: PaymentStatus.unpaid,
      status: OrderStatus.received,
      createdAt: DateTime(2026, 11, 30, 10, 30),
    );
    final pastOrder = Order(
      id: 'old0003',
      userId: 'preview-cust-multi-1',
      userName: 'Marco',
      items: const [
        OrderItem(itemId: 'moc', name: 'Caffe Mocha', qty: 1, unitPrice: 160.0),
      ],
      total: 160.0,
      type: OrderType.pickup,
      payment: PaymentMethod.stripe,
      paymentStatus: PaymentStatus.paid,
      status: OrderStatus.completed,
      createdAt: DateTime(2026, 11, 29, 15, 0),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((_) => _FixedAuthNotifier()),
          activeOrdersStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value([olderActive, newerActive])),
          orderHistoryStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value([pastOrder])),
          menuStreamProvider.overrideWith((_) => Stream.value(const [])),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OrderHistoryScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Filter chips exist ('Completed' replaces 'Past')
    expect(find.text('All (3)'), findsOneWidget);
    expect(find.text('Active (2)'), findsOneWidget);
    expect(find.text('Completed (1)'), findsOneWidget);
    expect(find.text('Past (1)'), findsNothing);

    // Pickup active order must NOT show Track button; only active Delivery shows Track
    expect(find.text('Track'), findsOneWidget);

    // All 3 orders displayed cleanly as OrderCards (newest active first)
    final cards = tester.widgetList<OrderCard>(find.byType(OrderCard)).toList();
    expect(cards.length, 3);
    expect(cards[0].order.id, 'xyz0002');
    expect(cards[1].order.id, 'abc0001');
    expect(cards[2].order.id, 'old0003');

    // Verify typographic hierarchy: Order Title (PlayfairDisplay) != Order ID pill (#BB0002, Figtree)
    final titleText = tester.widget<Text>(find.text('Spanish Latte').first);
    final idText = tester.widget<Text>(find.text('#BB0002').first);
    expect(titleText.style?.fontFamily, isNot(equals(idText.style?.fontFamily)));
    expect(titleText.style?.fontSize, greaterThan(idText.style?.fontSize ?? 0));

    // Switch filter to Completed (1)
    await tester.tap(find.text('Completed (1)'));
    await tester.pumpAndSettle();
    expect(find.byType(OrderCard), findsOneWidget);
    expect(find.text('Caffe Mocha'), findsOneWidget);
    expect(find.text('Spanish Latte'), findsNothing);

    // Switch filter to Active (2)
    await tester.tap(find.text('Active (2)'));
    await tester.pumpAndSettle();
    expect(find.byType(OrderCard), findsNWidgets(2));
    expect(find.text('Caffe Mocha'), findsNothing);
    expect(find.text('Cancelled (0)'), findsOneWidget);
  });

  testWidgets(
      'OrderHistoryScreen shows dedicated Cancelled chip and section with cancel reason and refund status',
      (tester) async {
    final cancelledOrder = Order(
      id: 'canc001',
      userId: 'preview-cust-multi-1',
      userName: 'Marco',
      items: const [
        OrderItem(itemId: 'lat', name: 'Spanish Latte', qty: 1, unitPrice: 145),
      ],
      total: 190,
      type: OrderType.delivery,
      address: 'IT Park',
      payment: PaymentMethod.card,
      paymentStatus: PaymentStatus.refunded,
      refundStatus: RefundStatus.refunded,
      refundAmount: 190,
      cancelReason: 'Out of oat milk',
      status: OrderStatus.cancelled,
      createdAt: DateTime(2026, 12, 3, 12, 0),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((_) => _FixedAuthNotifier()),
          activeOrdersStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value(const [])),
          orderHistoryStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value([cancelledOrder])),
          menuStreamProvider.overrideWith((_) => Stream.value(const [])),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OrderHistoryScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Cancelled (1)'), findsOneWidget);
    expect(find.text('Cancelled Orders (1)'), findsOneWidget);
    expect(find.text('Reason: Out of oat milk'), findsOneWidget);
    expect(find.text('REFUNDED ₱ 190'), findsOneWidget);
  });

  testWidgets(
      'Multi-item OrderCard displays all items without +2 more title or collapsible pill',
      (tester) async {
    final multiItemOrder = Order(
      id: 'ord-multi-items',
      userId: 'preview-cust-multi-1',
      userName: 'Marco',
      items: const [
        OrderItem(itemId: 'moc', name: 'Mocha', qty: 1, unitPrice: 150.0),
        OrderItem(itemId: 'ame', name: 'Americano', qty: 1, unitPrice: 120.0),
        OrderItem(
          itemId: 'mug',
          name: 'Minimalist Ceramic Barista Mug',
          qty: 1,
          unitPrice: 320.0,
        ),
      ],
      total: 590.0,
      type: OrderType.delivery,
      address: 'Savemore Market, Cebu',
      payment: PaymentMethod.cash,
      paymentStatus: PaymentStatus.unpaid,
      status: OrderStatus.received,
      createdAt: DateTime(2026, 12, 3, 9, 19),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((_) => _FixedAuthNotifier()),
          activeOrdersStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value([multiItemOrder])),
          orderHistoryStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value(const [])),
          menuStreamProvider.overrideWith((_) => Stream.value(const [])),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: OrderHistoryScreen(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // No "+ 2 more" anywhere for order items
    expect(find.textContaining('+ 2 more'), findsNothing);
    expect(find.textContaining('more items'), findsNothing);
    expect(find.byKey(const Key('order_more_items_ord-multi-items')), findsNothing);

    // Every item in the order is displayed directly inside the card
    expect(
      find.text('Mocha, Americano, Minimalist Ceramic Barista Mug'),
      findsOneWidget,
    );
    expect(
      find.text('1x Mocha, 1x Americano, 1x Minimalist Ceramic Barista Mug'),
      findsOneWidget,
    );
  });

  testWidgets(
      'OrderHistoryScreen shows first 3 orders per section and "+2 more orders" below when 5 orders exist',
      (tester) async {
    tester.view.physicalSize = const Size(1080, 1920);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final fivePastOrders = List.generate(
      5,
      (i) => Order(
        id: 'past-$i',
        userId: 'preview-cust-multi-1',
        userName: 'Marco',
        items: [
          OrderItem(
            itemId: 'esp-$i',
            name: 'Coffee #$i',
            qty: 1,
            unitPrice: 120.0,
          ),
        ],
        total: 120.0,
        type: OrderType.pickup,
        payment: PaymentMethod.stripe,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.completed,
        createdAt: DateTime(2026, 12, 1, 10 + i),
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith((_) => _FixedAuthNotifier()),
          activeOrdersStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value(const [])),
          orderHistoryStreamProvider('preview-cust-multi-1')
              .overrideWith((_) => Stream.value(fivePastOrders)),
          menuStreamProvider.overrideWith((_) => Stream.value(const [])),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OrderHistoryScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Initially only top 3 newest orders render ("Coffee #4", "#3", "#2")
    expect(find.byType(OrderCard), findsNWidgets(3));
    expect(find.text('+ 2 more orders'), findsOneWidget);
    expect(find.text('Coffee #0'), findsNothing);

    // Tapping "+ 2 more orders" reveals all 5 orders
    await tester.tap(find.text('+ 2 more orders'));
    await tester.pumpAndSettle();
    expect(find.byType(OrderCard), findsNWidgets(5));
    expect(find.text('Coffee #0'), findsOneWidget);
    expect(find.text('Show fewer orders'), findsOneWidget);
  });
}
