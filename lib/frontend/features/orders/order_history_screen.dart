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

class OrderHistoryScreen extends ConsumerWidget {
  const OrderHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;

    final user = ref.watch(authProvider).profile;
    final uid = user?.uid ?? '';

    final activeAsync = ref.watch(activeOrdersStreamProvider(uid));
    final historyAsync = ref.watch(orderHistoryStreamProvider(uid));
    final activeOrders = activeAsync.valueOrNull ?? [];
    final historyOrders = historyAsync.valueOrNull ?? [];
    final menuItems = ref.watch(menuStreamProvider).valueOrNull ?? [];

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
                style: GoogleFonts.figtree(
                  fontSize: 20,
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

    void handleReorder(Order order) {
      int addedCount = 0;
      final cartNotifier = ref.read(cartProvider.notifier);

      for (final item in order.items) {
        final menuItem = menuItems
            .where((m) => m.id == item.itemId || m.name == item.name)
            .firstOrNull;

        if (menuItem != null && menuItem.isAvailable) {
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

    final firstActive = activeOrders.isNotEmpty ? activeOrders.first : null;
    final bannerIcon = switch (firstActive?.type) {
      OrderType.pickup => Icons.store_mall_directory_rounded,
      OrderType.dineIn => Icons.table_restaurant_rounded,
      _ => Icons.delivery_dining_rounded,
    };
    final bannerTitle = switch (firstActive?.type) {
      OrderType.pickup =>
        'Pickup • ${firstActive?.pickupTime ?? 'ASAP (10–15 mins)'}',
      OrderType.dineIn =>
        'Dine-In • ${firstActive?.tableNo ?? 'Open Seating'}',
      _ => 'Estimated Delivery: 15–20 mins',
    };
    final bannerSubtitle = switch (firstActive?.status) {
      OrderStatus.received => firstActive?.paymentStatus == PaymentStatus.paid
          ? 'Order placed — waiting for staff to prepare • Tap to track'
          : 'Awaiting payment confirmation • Tap to track',
      OrderStatus.preparing => 'Barista is preparing your order • Tap to track',
      OrderStatus.ready => switch (firstActive?.type) {
          OrderType.pickup =>
            'Ready for pickup at ${firstActive?.branchName ?? 'CafeGO Cebu'}!',
          OrderType.dineIn =>
            'Ready to serve at ${firstActive?.tableNo ?? 'your table'}!',
          _ => 'Your order is on the way! Tap to track',
        },
      _ => '${firstActive?.branchName ?? 'CafeGO Cebu'} • Tap to track',
    };

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      children: [
        Text(
          'Your orders',
          style: GoogleFonts.figtree(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: inkCol,
          ),
        ),
        const SizedBox(height: 14),

        // Prominent Active Order Tracking Card
        if (firstActive != null) ...[
          GestureDetector(
            onTap: () => context.go('/order/${firstActive.id}'),
            child: Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isDark
                      ? const [Color(0xFF382319), Color(0xFF1E1410)]
                      : const [Color(0xFF4A2C1B), Color(0xFF2E190E)],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF1E1410).withValues(alpha: 0.35),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: const Color(0xFFD49755),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Icon(
                      bannerIcon,
                      color: const Color(0xFF1E1410),
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          bannerTitle,
                          style: GoogleFonts.figtree(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: const Color(0xFFF7F1EB),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          bannerSubtitle,
                          style: GoogleFonts.figtree(
                            fontSize: 12,
                            color: const Color(0xFFD4C8C2),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const Icon(
                    Icons.arrow_forward_ios_rounded,
                    color: Color(0xFFD49755),
                    size: 16,
                  ),
                ],
              ),
            ),
          ),
        ],

        if (activeOrders.isNotEmpty) ...[
          Text(
            'Active Orders (${activeOrders.length})',
            style: GoogleFonts.figtree(
              fontSize: 14,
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
              onReorder: () => handleReorder(order),
            );
          }),
          const SizedBox(height: 12),
        ],

        if (historyOrders.isNotEmpty) ...[
          Text(
            'Order History (${historyOrders.length})',
            style: GoogleFonts.figtree(
              fontSize: 14,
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
              onReorder: () => handleReorder(order),
            );
          }),
        ],
      ],
    );
  }
}
