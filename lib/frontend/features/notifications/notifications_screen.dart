import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/frontend/features/admin/widgets/order_details_modal.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'notifications_provider.dart';

class NotificationsScreen extends ConsumerWidget {
  const NotificationsScreen({super.key});

  IconData _iconForType(String type) {
    return switch (type) {
      NotificationEventType.paymentPaid => Icons.verified_rounded,
      NotificationEventType.paymentFailed => Icons.error_outline_rounded,
      NotificationEventType.orderPreparing => Icons.coffee_maker_rounded,
      NotificationEventType.orderReady => Icons.takeout_dining_rounded,
      NotificationEventType.driverAssigned ||
      NotificationEventType.driverReassigned ||
      NotificationEventType.outForDelivery =>
        Icons.delivery_dining_rounded,
      NotificationEventType.orderCompleted => Icons.check_circle_rounded,
      NotificationEventType.orderCancelled => Icons.cancel_rounded,
      NotificationEventType.refundPending ||
      NotificationEventType.refundRefunded ||
      NotificationEventType.refundFailed =>
        Icons.currency_exchange_rounded,
      _ => Icons.receipt_long_rounded,
    };
  }

  Color _colorForType(String type, Color brandCol) {
    return switch (type) {
      NotificationEventType.paymentPaid ||
      NotificationEventType.orderCompleted ||
      NotificationEventType.refundRefunded =>
        AppColors.ok,
      NotificationEventType.paymentFailed ||
      NotificationEventType.orderCancelled ||
      NotificationEventType.refundFailed =>
        AppColors.bad,
      NotificationEventType.refundPending ||
      NotificationEventType.driverReassigned =>
        AppColors.warn,
      _ => brandCol,
    };
  }

  Future<void> _openNotificationOrder(
    BuildContext context,
    WidgetRef ref,
    AppNotification item,
  ) async {
    if (!item.isRead) {
      await ref.read(notificationRepositoryProvider).markAsRead(item.id);
    }
    if (!context.mounted) return;

    final role = (ref.read(authProvider).profile?.role ?? 'customer')
        .trim()
        .toLowerCase();
    if (role == 'customer') {
      context.go('/order/${item.orderId}');
      return;
    }

    if (role == 'admin' || role == 'staff') {
      try {
        final order =
            await ref.read(orderRepositoryProvider).getOrder(item.orderId);
        if (context.mounted) {
          await OrderDetailsModal.show(context, order);
          return;
        }
      } catch (_) {}
    }

    if (context.mounted) {
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(role == 'driver'
            ? '/driver'
            : role == 'staff'
                ? '/staff'
                : '/admin');
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final bgCol = isDark ? AppColors.bgDark : AppColors.bgLight;
    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    final notificationsAsync = ref.watch(notificationsStreamProvider);
    final items = notificationsAsync.valueOrNull ?? const <AppNotification>[];
    final unreadCount = items.where((n) => !n.isRead).length;

    return Scaffold(
      backgroundColor: bgCol,
      appBar: AppBar(
        title: Text(
          'Notifications',
          style: GoogleFonts.playfairDisplay(
            fontWeight: FontWeight.w800,
            fontSize: 20,
          ),
        ),
        actions: [
          if (unreadCount > 0)
            TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () => ref
                  .read(notificationRepositoryProvider)
                  .markAllAsRead(items),
              child: const Text('Mark all read'),
            ),
          if (items.isNotEmpty)
            TextButton(
              key: const Key('clear_all_notifications_btn'),
              style: TextButton.styleFrom(
                foregroundColor: AppColors.bad,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              onPressed: () async {
                final messenger = ScaffoldMessenger.of(context);
                try {
                  await ref
                      .read(notificationRepositoryProvider)
                      .clearAllNotifications(items);
                  messenger
                    ..removeCurrentSnackBar()
                    ..showSnackBar(
                      const SnackBar(
                        content: Text('All notifications cleared.'),
                      ),
                    );
                } catch (e) {
                  messenger
                    ..removeCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        content: Text('Could not clear notifications: $e'),
                      ),
                    );
                }
              },
              child: const Text('Clear All'),
            ),
        ],
      ),
      body: notificationsAsync.isLoading && !notificationsAsync.hasValue
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
              ? LayoutBuilder(
                  builder: (context, constraints) {
                    return RefreshIndicator(
                      onRefresh: () async {
                        ref.invalidate(notificationsStreamProvider);
                        await Future<void>.delayed(
                          const Duration(milliseconds: 250),
                        );
                      },
                      child: SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: constraints.maxHeight,
                          ),
                          child: Center(
                            child: Padding(
                              padding: const EdgeInsets.all(32),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.notifications_none_rounded,
                                    size: 48,
                                    color: muteCol,
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    'All caught up!',
                                    style: GoogleFonts.playfairDisplay(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w700,
                                      color: inkCol,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Order updates, cancellations, and refund alerts appear here in real time.',
                                    textAlign: TextAlign.center,
                                    style: GoogleFonts.figtree(
                                      fontSize: 13,
                                      color: muteCol,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                )
              : RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(notificationsStreamProvider);
                    await Future<void>.delayed(
                      const Duration(milliseconds: 250),
                    );
                  },
                  child: ListView.separated(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    final accent = _colorForType(item.type, brandCol);
                    final timeText = item.createdAt != null
                        ? DateFormat('MMM d, h:mm a').format(item.createdAt!)
                        : 'Just now';

                    return InkWell(
                      onTap: () => _openNotificationOrder(context, ref, item),
                      borderRadius: BorderRadius.circular(16),
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: item.isRead
                              ? cardBg
                              : accent.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(
                            color: item.isRead
                                ? lineCol
                                : accent.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: accent.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: Icon(
                                _iconForType(item.type),
                                color: accent,
                                size: 20,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          item.title,
                                          style: GoogleFonts.figtree(
                                            fontSize: 14,
                                            fontWeight: item.isRead
                                                ? FontWeight.w600
                                                : FontWeight.w800,
                                            color: inkCol,
                                          ),
                                        ),
                                      ),
                                      if (!item.isRead)
                                        Container(
                                          width: 8,
                                          height: 8,
                                          decoration: BoxDecoration(
                                            color: accent,
                                            shape: BoxShape.circle,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    item.message,
                                    style: GoogleFonts.figtree(
                                      fontSize: 12.5,
                                      color: muteCol,
                                      height: 1.35,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    timeText,
                                    style: GoogleFonts.figtree(
                                      fontSize: 11,
                                      color: muteCol,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                  ),
                ),
    );
  }
}
