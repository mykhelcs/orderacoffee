import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/order_card.dart';
import '../auth/auth_provider.dart';
import '../cart/cart_provider.dart';
import '../menu/menu_provider.dart';
import 'orders_provider.dart';

enum _OrderListFilter { all, active, past }

class OrderHistoryScreen extends ConsumerStatefulWidget {
  const OrderHistoryScreen({super.key});

  @override
  ConsumerState<OrderHistoryScreen> createState() => _OrderHistoryScreenState();
}

class _OrderHistoryScreenState extends ConsumerState<OrderHistoryScreen> {
  _OrderListFilter _filter = _OrderListFilter.all;

  List<Order> _sortedNewestFirst(List<Order> source) {
    final copy = [...source];
    copy.sort((a, b) {
      final aTime = a.createdAt ?? a.updatedAt ?? DateTime(0);
      final bTime = b.createdAt ?? b.updatedAt ?? DateTime(0);
      return bTime.compareTo(aTime);
    });
    return copy;
  }

  void _handleReorder(Order order, List menuItems) {
    int addedCount = 0;
    final cartNotifier = ref.read(cartProvider.notifier);

    for (final item in order.items) {
      final menuItem = menuItems
          .where((m) => m.id == item.itemId || m.name == item.name)
          .firstOrNull;

      if (menuItem != null && menuItem.isAvailable == true) {
        cartNotifier.addLine(
          menuItem,
          CartCustomizations.fromMap(item.customizations),
          item.qty,
          note: item.note,
        );
        addedCount++;
      }
    }

    if (addedCount > 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Added to cart with your saved customizations!'),
        ),
      );
      context.go('/cart');
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Those items are sold out right now.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;

    final user = ref.watch(authProvider).profile;
    final uid = user?.uid ?? '';

    final activeAsync = ref.watch(activeOrdersStreamProvider(uid));
    final historyAsync = ref.watch(orderHistoryStreamProvider(uid));
    final activeOrders =
        _sortedNewestFirst(activeAsync.valueOrNull ?? const <Order>[]);
    final historyOrders =
        _sortedNewestFirst(historyAsync.valueOrNull ?? const <Order>[]);
    final menuItems = ref.watch(menuStreamProvider).valueOrNull ?? const [];

    if (activeAsync.isLoading &&
        historyAsync.isLoading &&
        !activeAsync.hasValue &&
        !historyAsync.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }

    if (activeOrders.isEmpty && historyOrders.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'No orders yet',
                style: GoogleFonts.playfairDisplay(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: inkCol,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Your past orders and favorites will show up here for one-tap reordering.',
                style: GoogleFonts.figtree(
                  fontSize: 14,
                  color: muteCol,
                ),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              GhostButton(
                label: 'Start an order',
                onPressed: () => context.go('/'),
              ),
            ],
          ),
        ),
      );
    }

    final totalCount = activeOrders.length + historyOrders.length;
    final showActive = _filter != _OrderListFilter.past;
    final showPast = _filter != _OrderListFilter.active;

    Widget buildFilterChip(
      _OrderListFilter value,
      String label,
    ) {
      final selected = _filter == value;
      return ChoiceChip(
        label: Text(
          label,
          style: GoogleFonts.figtree(
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
            color: selected ? cardBg : inkCol,
          ),
        ),
        selected: selected,
        selectedColor: inkCol,
        backgroundColor: cardBg,
        onSelected: (_) => setState(() => _filter = value),
      );
    }

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
      children: [
        Text(
          'Your orders',
          style: GoogleFonts.playfairDisplay(
            fontSize: 24,
            fontWeight: FontWeight.w800,
            color: inkCol,
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            buildFilterChip(_OrderListFilter.all, 'All ($totalCount)'),
            buildFilterChip(
              _OrderListFilter.active,
              'Active (${activeOrders.length})',
            ),
            buildFilterChip(
              _OrderListFilter.past,
              'Past (${historyOrders.length})',
            ),
          ],
        ),
        const SizedBox(height: 16),
        if (showActive && activeOrders.isNotEmpty) ...[
          Text(
            'Active Orders (${activeOrders.length})',
            style: GoogleFonts.figtree(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: muteCol,
            ),
          ),
          const SizedBox(height: 8),
          ...activeOrders.map((order) {
            return OrderCard(
              order: order,
              onTap: () => context.go('/order-receipt/${order.id}'),
              onTrack: () => context.go('/order/${order.id}'),
              onReorder: () => _handleReorder(order, menuItems),
            );
          }),
          const SizedBox(height: 10),
        ] else if (_filter == _OrderListFilter.active &&
            activeOrders.isEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                'No active orders right now.',
                style: GoogleFonts.figtree(fontSize: 14, color: muteCol),
              ),
            ),
          ),
        ],
        if (showPast && historyOrders.isNotEmpty) ...[
          Text(
            'Order History (${historyOrders.length})',
            style: GoogleFonts.figtree(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: muteCol,
            ),
          ),
          const SizedBox(height: 8),
          ...historyOrders.map((order) {
            return OrderCard(
              order: order,
              onTap: () => context.go('/order-receipt/${order.id}'),
              onTrack: () => context.go('/order/${order.id}'),
              onReorder: () => _handleReorder(order, menuItems),
            );
          }),
        ] else if (_filter == _OrderListFilter.past &&
            historyOrders.isEmpty) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                'No past orders yet.',
                style: GoogleFonts.figtree(fontSize: 14, color: muteCol),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
