import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/frontend/widgets/app_logo.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/cancel_order_dialog.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/notification_bell_button.dart';
import 'package:orderacoffee/frontend/widgets/status_badge.dart';

class StaffScreen extends ConsumerStatefulWidget {
  const StaffScreen({super.key});

  @override
  ConsumerState<StaffScreen> createState() => _StaffScreenState();
}

class _StaffScreenState extends ConsumerState<StaffScreen> {
  static const List<String> _managedTables = [
    'Table 1',
    'Table 2',
    'Table 3',
    'Table 4',
    'Table 5',
    'Table 6',
    'Bar Counter',
    'Al Fresco',
  ];

  String _selectedFilter = 'All';
  Timer? _prepTicker;
  final Set<String> _advancingOrderIds = {};

  @override
  void initState() {
    super.initState();
    // 1-second ticker to update elapsed prep timers smoothly in real time
    _prepTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _prepTicker?.cancel();
    super.dispose();
  }

  String _formatElapsedTime(DateTime? createdAt) {
    if (createdAt == null) return '00:00';
    final diff = DateTime.now().difference(createdAt);
    if (diff.isNegative) return '00:00';
    final mins = diff.inMinutes.toString().padLeft(2, '0');
    final secs = (diff.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<void> _cancelOrderFromKds(BuildContext context, Order order) async {
    final reason = await showCancelOrderDialog(
      context,
      order: order,
      isStaffOrAdmin: true,
    );
    if (reason == null || !context.mounted) return;
    try {
      final staffUid = ref.read(authProvider).profile?.uid ?? 'staff';
      final res = await ref.read(ordersProvider.notifier).cancelOrderWithReason(
            order.id,
            cancelReason: reason,
            asStaff: true,
            cancelledBy: staffUid,
            cancelledByRole: 'staff',
          );
      if (context.mounted) {
        final refundNote = res.refundProcessed
            ? ' & refunded ${peso(res.refundAmount ?? order.total)}'
            : (res.refundFailed ? ' (refund failed — admin alerted)' : '');
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Order ${order.shortCode} cancelled$refundNote.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Unable to cancel order: $e')),
        );
      }
    }
  }

  Future<void> _advanceOrderStatus(
    BuildContext context,
    String orderId,
    OrderStatus next,
  ) async {
    if (_advancingOrderIds.contains(orderId)) return;
    setState(() => _advancingOrderIds.add(orderId));
    try {
      await ref.read(ordersProvider.notifier).advanceStatus(orderId, next);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..removeCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Failed to update order status: $e')),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _advancingOrderIds.remove(orderId));
      }
    }
  }

  void _showCashierDrawer(BuildContext context, Order order) {
    final total = order.total;
    final cashCtrl = TextEditingController(text: total.toStringAsFixed(0));
    double cashReceived = total;
    double change = 0.0;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            final theme = Theme.of(ctx);
            final isDark = theme.brightness == Brightness.dark;
            final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
            final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
            final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
            final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

            void updateCash(double val) {
              setSheetState(() {
                cashReceived = val;
                cashCtrl.text = val.toStringAsFixed(0);
                change = cashReceived >= total ? cashReceived - total : 0.0;
              });
            }

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: Container(
                padding: const EdgeInsets.all(22),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                  border: Border.all(color: lineCol),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                    Center(
                      child: Container(
                        width: 40,
                        height: 4,
                        decoration: BoxDecoration(
                          color: lineCol,
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Cash Register / Payment',
                          style: GoogleFonts.playfairDisplay(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: inkCol,
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => Navigator.pop(ctx),
                        ),
                      ],
                    ),
                    Text(
                      'Customer: ${order.userName.isNotEmpty ? order.userName : 'Customer'} • Method: ${order.payment.label}',
                      style: GoogleFonts.figtree(color: Colors.grey, fontSize: 13),
                    ),
                    const SizedBox(height: 16),

                    // Total Due Banner
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: brandCol.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Total Amount Due',
                            style: GoogleFonts.figtree(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: inkCol,
                            ),
                          ),
                          Text(
                            peso(total),
                            style: GoogleFonts.figtree(
                              fontSize: 20,
                              fontWeight: FontWeight.w900,
                              color: brandCol,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // Quick Cash Chips
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        ActionChip(
                          label: const Text('Exact'),
                          onPressed: () => updateCash(total),
                        ),
                        ActionChip(
                          label: const Text('₱500'),
                          onPressed: () => updateCash(500.0),
                        ),
                        ActionChip(
                          label: const Text('₱1,000'),
                          onPressed: () => updateCash(1000.0),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),

                    // Amount Received Field
                    TextField(
                      controller: cashCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Cash Tendered / Amount Received (₱)',
                        prefixIcon: Icon(Icons.payments_outlined),
                      ),
                      onChanged: (val) {
                        final parsed = double.tryParse(val) ?? 0.0;
                        setSheetState(() {
                          cashReceived = parsed;
                          change = cashReceived >= total ? cashReceived - total : 0.0;
                        });
                      },
                    ),
                    const SizedBox(height: 14),

                    // Change Calculation Box
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: change > 0
                            ? Colors.green.withValues(alpha: 0.12)
                            : Colors.grey.withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Change to Return',
                            style: GoogleFonts.figtree(
                              fontWeight: FontWeight.w700,
                              color: inkCol,
                            ),
                          ),
                          Text(
                            peso(change),
                            style: GoogleFonts.figtree(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: change > 0 ? Colors.green[700] : inkCol,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),

                    BrandButton(
                      label: 'Confirm Cash Receipt',
                      onPressed: cashReceived >= total
                          ? () async {
                              Navigator.pop(ctx);
                              final staffUid = ref.read(authProvider).profile?.uid;
                              try {
                                await ref.read(ordersProvider.notifier).markPaymentPaid(
                                      order.id,
                                      handledBy: staffUid,
                                    );
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Payment recorded! Change: ${peso(change)}'),
                                      backgroundColor: Colors.green,
                                    ),
                                  );
                                }
                              } catch (e) {
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Failed to record payment: $e'),
                                    ),
                                  );
                                }
                              }
                            }
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          );
          },
        );
      },
    ).whenComplete(cashCtrl.dispose);
  }

  void _showTableManagerSheet(BuildContext context) {
    var selectedBranch = kCafeBranches.first;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Consumer(
          builder: (ctx, ref, _) {
            return StatefulBuilder(
              builder: (ctx, setSheetState) {
                final theme = Theme.of(ctx);
                final isDark = theme.brightness == Brightness.dark;
                final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
                final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
                final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
                final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
                final allOrders =
                    ref.watch(allOrdersStreamProvider).valueOrNull ??
                        const <Order>[];

                return Container(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.78,
                  ),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(24),
                    ),
                    border: Border.all(color: lineCol),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Center(
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: lineCol,
                            borderRadius: BorderRadius.circular(99),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Dine-In Table Availability',
                              style: GoogleFonts.playfairDisplay(
                                fontSize: 19,
                                fontWeight: FontWeight.w800,
                                color: inkCol,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.pop(ctx),
                          ),
                        ],
                      ),
                      Text(
                        'Release finished tables or reserve seats per branch.',
                        style: GoogleFonts.figtree(
                          fontSize: 12.5,
                          color: muteCol,
                        ),
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 36,
                        child: ListView.separated(
                          scrollDirection: Axis.horizontal,
                          itemCount: kCafeBranches.length,
                          separatorBuilder: (_, __) => const SizedBox(width: 8),
                          itemBuilder: (_, idx) {
                            final branch = kCafeBranches[idx];
                            final sel = branch.id == selectedBranch.id;
                            return ChoiceChip(
                              label: Text(
                                branch.name.replaceFirst('CafeGO ', ''),
                                style: GoogleFonts.figtree(
                                  fontSize: 12,
                                  fontWeight:
                                      sel ? FontWeight.w700 : FontWeight.w500,
                                  color: sel ? cardBg : inkCol,
                                ),
                              ),
                              selected: sel,
                              selectedColor: inkCol,
                              onSelected: (_) =>
                                  setSheetState(() => selectedBranch = branch),
                            );
                          },
                        ),
                      ),
                      const SizedBox(height: 14),
                      Expanded(
                        child: ListView.separated(
                          itemCount: _managedTables.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final table = _managedTables[idx];
                            final occupied =
                                OrderRepository.isTableOccupiedForBranch(
                              selectedBranch.id,
                              table,
                              allOrders,
                            );
                            return Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: occupied
                                    ? AppColors.bad.withValues(alpha: 0.08)
                                    : AppColors.ok.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: occupied
                                      ? AppColors.bad.withValues(alpha: 0.35)
                                      : AppColors.ok.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    occupied
                                        ? Icons.lock_outline_rounded
                                        : Icons.event_seat_rounded,
                                    color:
                                        occupied ? AppColors.bad : AppColors.ok,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          table,
                                          style: GoogleFonts.figtree(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: inkCol,
                                          ),
                                        ),
                                        Text(
                                          occupied
                                              ? 'Occupied / Reserved'
                                              : 'Available',
                                          style: GoogleFonts.figtree(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: occupied
                                                ? AppColors.bad
                                                : AppColors.ok,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  Flexible(
                                    child: OutlinedButton(
                                      onPressed: () async {
                                        await ref
                                            .read(orderRepositoryProvider)
                                            .setManualTableOccupied(
                                              branchId: selectedBranch.id,
                                              tableNo: table,
                                              occupied: !occupied,
                                            );
                                        if (ctx.mounted) {
                                          setSheetState(() {});
                                        }
                                      },
                                      child: Text(
                                        occupied
                                            ? 'Mark Available'
                                            : 'Mark Occupied',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgCol = isDark ? AppColors.bgDark : AppColors.bgLight;
    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    final allOrders = ref.watch(liveQueueStreamProvider).valueOrNull ?? [];
    final cancelledOrders =
        ref.watch(cancelledOrdersStreamProvider).valueOrNull ??
            allOrders.where((o) => o.status == OrderStatus.cancelled).toList();

    // Filter orders
    final queue = _selectedFilter == 'cancelled'
        ? [...cancelledOrders]
        : allOrders.where((o) {
            if (_selectedFilter == 'All') return true;
            if (_selectedFilter == 'ready') {
              return o.status == OrderStatus.ready ||
                  o.status == OrderStatus.outForDelivery;
            }
            return o.status.value.toLowerCase() ==
                _selectedFilter.toLowerCase();
          }).toList();

    if (_selectedFilter == 'cancelled') {
      queue.sort((a, b) =>
          (b.cancelledAt ?? b.updatedAt ?? b.createdAt ?? DateTime(0))
              .compareTo(
                  a.cancelledAt ?? a.updatedAt ?? a.createdAt ?? DateTime(0)));
    } else {
      // FIFO sort: oldest first
      queue.sort((a, b) =>
          (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0)));
    }

    final receivedCount =
        allOrders.where((o) => o.status == OrderStatus.received).length;
    final preparingCount =
        allOrders.where((o) => o.status == OrderStatus.preparing).length;
    final readyCount = allOrders
        .where((o) =>
            o.status == OrderStatus.ready ||
            o.status == OrderStatus.outForDelivery)
        .length;
    final cancelledCount = cancelledOrders.length;

    return Scaffold(
      backgroundColor: bgCol,
      body: SafeArea(
        child: Column(
          children: [
            // ── Top Bar ──
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: cardBg,
                border: Border(bottom: BorderSide(color: lineCol)),
              ),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      const AppLogo(fontSize: 16),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: brandCol.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: brandCol.withValues(alpha: 0.5),
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Icons.coffee_maker_rounded,
                              size: 12,
                              color: Color(0xFFD4A373),
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'KITCHEN QUEUE (KDS)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.figtree(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.4,
                                  color: brandCol,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      NotificationBellButton(iconColor: muteCol),
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        onPressed: () => _showTableManagerSheet(context),
                        icon: const Icon(
                          Icons.table_restaurant_rounded,
                          size: 18,
                        ),
                        label: Text(
                          'Tables',
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Sign Out',
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        padding: const EdgeInsets.all(6),
                        icon: Icon(
                          Icons.logout_rounded,
                          size: 20,
                          color: muteCol,
                        ),
                        onPressed: () async {
                          await ref.read(authProvider.notifier).signOut();
                          if (context.mounted) {
                            context.go('/login');
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // ── Stats Row ──
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  _buildStatPill('Received', receivedCount, const Color(0xFFD4A373), 'received'),
                  const SizedBox(width: 6),
                  _buildStatPill('Preparing', preparingCount, const Color(0xFFE29578), 'preparing'),
                  const SizedBox(width: 6),
                  _buildStatPill('Ready', readyCount, const Color(0xFF2A9D8F), 'ready'),
                  const SizedBox(width: 6),
                  _buildStatPill('Cancelled', cancelledCount, AppColors.bad, 'cancelled'),
                  const SizedBox(width: 6),
                  _buildStatPill('All Queue', allOrders.length, brandCol, 'All'),
                ],
              ),
            ),

            // ── Queue Tickets List ──
            Expanded(
              child: queue.isEmpty
                  ? LayoutBuilder(
                      builder: (context, constraints) {
                        return RefreshIndicator(
                          onRefresh: () async {
                            ref.invalidate(liveQueueStreamProvider);
                            ref.invalidate(cancelledOrdersStreamProvider);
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
                                  padding: const EdgeInsets.all(24),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(Icons.done_all_rounded, size: 48, color: brandCol),
                                      const SizedBox(height: 12),
                                      Text(
                                        'All Orders Cleared!',
                                        textAlign: TextAlign.center,
                                        style: GoogleFonts.playfairDisplay(
                                          fontSize: 18,
                                          fontWeight: FontWeight.w700,
                                          color: inkCol,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'New customer orders will ring here automatically.',
                                        textAlign: TextAlign.center,
                                        style: GoogleFonts.figtree(color: muteCol, fontSize: 13),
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
                        ref.invalidate(liveQueueStreamProvider);
                        ref.invalidate(cancelledOrdersStreamProvider);
                        await Future<void>.delayed(
                          const Duration(milliseconds: 250),
                        );
                      },
                      child: ListView.builder(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
                        itemCount: queue.length,
                      itemBuilder: (context, index) {
                        final order = queue[index];
                        final elapsed = _formatElapsedTime(order.createdAt);
                        final isUnpaid = order.paymentStatus != PaymentStatus.paid;
                        final needsPrepayBeforePrep =
                            order.requiresPrepayment && isUnpaid;
                        final isCodUnpaidDelivery =
                            order.type == OrderType.delivery &&
                                order.payment == PaymentMethod.cash &&
                                isUnpaid;

                        final isAdvancing = _advancingOrderIds.contains(order.id);
                        return Container(
                          key: ValueKey('kds_order_${order.id}'),
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                              color: order.status == OrderStatus.received
                                  ? const Color(0xFFD4A373)
                                  : lineCol,
                              width: order.status == OrderStatus.received ? 1.5 : 1.0,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // Ticket Header: Customer + Prep Timer + Status Badge
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    child: Text(
                                      order.userName.isNotEmpty ? order.userName : 'Customer',
                                      style: GoogleFonts.playfairDisplay(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        color: inkCol,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Flexible(
                                    child: Wrap(
                                      spacing: 6,
                                      runSpacing: 4,
                                      alignment: WrapAlignment.end,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                          decoration: BoxDecoration(
                                            color: Colors.redAccent.withValues(alpha: 0.12),
                                            borderRadius: BorderRadius.circular(8),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              const Icon(Icons.timer_outlined, size: 13, color: Colors.redAccent),
                                              const SizedBox(width: 4),
                                              Text(
                                                elapsed,
                                                style: GoogleFonts.figtree(
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.redAccent,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        StatusBadge(status: order.status),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),

                              // Order Type & Payment Info
                              Text(
                                '${order.type == OrderType.dineIn ? 'Dine-In • ${order.tableNo == null ? '-' : (order.tableNo!.toLowerCase().contains('table') || order.tableNo == 'Open Seating' || order.tableNo == 'Bar Counter' || order.tableNo == 'Al Fresco' ? order.tableNo : 'Table ${order.tableNo}')}${order.serveware != null ? ' • ${order.serveware}' : ''}' : order.type == OrderType.delivery ? 'Delivery' : 'Pickup${order.pickupTime != null ? ' • ${order.pickupTime}' : ''}'} • ${order.payment.label} (${order.paymentStatus.name.toUpperCase()}) • ${peso(order.total)}',
                                style: GoogleFonts.figtree(fontSize: 12.5, color: muteCol),
                              ),
                              const Divider(height: 16),

                              // Items List with Full Customizations
                              ...order.items.map((item) {
                                final custom = item.customizationSummary;
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 6),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        '${item.qty}x ${item.name}',
                                        style: GoogleFonts.figtree(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 14,
                                          color: inkCol,
                                        ),
                                      ),
                                      if (custom.isNotEmpty)
                                        Text(
                                          custom,
                                          style: GoogleFonts.figtree(fontSize: 12, color: muteCol),
                                        ),
                                      if (item.note.isNotEmpty)
                                        Text(
                                          'Note: ${item.note}',
                                          style: GoogleFonts.figtree(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w600,
                                            color: AppColors.crema,
                                          ),
                                        ),
                                    ],
                                  ),
                                );
                              }),

                              if ((order.note ?? '').isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.withValues(alpha: 0.1),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    'Special Instruction: ${order.note}',
                                    style: GoogleFonts.figtree(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: inkCol,
                                    ),
                                  ),
                                ),
                              ],
                              const SizedBox(height: 12),

                              if (order.type == OrderType.dineIn &&
                                  order.tableNo != null &&
                                  order.tableNo!.isNotEmpty &&
                                  order.tableNo != 'Open Seating') ...[
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 10),
                                  child: Row(
                                    children: [
                                      Icon(
                                        order.tableReleased
                                            ? Icons.check_circle_outline_rounded
                                            : Icons.table_restaurant_outlined,
                                        size: 16,
                                        color: order.tableReleased
                                            ? AppColors.ok
                                            : AppColors.crema,
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          order.tableReleased
                                              ? '${order.tableNo} marked available'
                                              : '${order.tableNo} currently occupied',
                                          style: GoogleFonts.figtree(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                            color: order.tableReleased
                                                ? AppColors.ok
                                                : inkCol,
                                          ),
                                        ),
                                      ),
                                      if (!order.tableReleased)
                                        Flexible(
                                          child: OutlinedButton(
                                            onPressed: () async {
                                              await ref
                                                  .read(orderRepositoryProvider)
                                                  .markTableAvailable(
                                                    branchId: order.branchId ??
                                                        kCafeBranches.first.id,
                                                    tableNo: order.tableNo!,
                                                    orderId: order.id,
                                                  );
                                              if (context.mounted) {
                                                ScaffoldMessenger.of(context)
                                                  ..removeCurrentSnackBar()
                                                  ..showSnackBar(
                                                    SnackBar(
                                                      content: Text(
                                                        '${order.tableNo} is now marked available for customers.',
                                                      ),
                                                    ),
                                                  );
                                              }
                                            },
                                            style: OutlinedButton.styleFrom(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 6,
                                              ),
                                              minimumSize: Size.zero,
                                              tapTargetSize: MaterialTapTargetSize
                                                  .shrinkWrap,
                                            ),
                                            child: Text(
                                              'Mark ${order.tableNo} Available',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: GoogleFonts.figtree(
                                                fontSize: 11.5,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],

                              if (order.status == OrderStatus.received &&
                                  needsPrepayBeforePrep) ...[
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.warn.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color:
                                          AppColors.warn.withValues(alpha: 0.5),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.lock_clock_outlined,
                                        size: 16,
                                        color: AppColors.warn,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Awaiting Payment — Confirm payment before preparing',
                                          style: GoogleFonts.figtree(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: AppColors.warn,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                              ] else if (order.status == OrderStatus.received &&
                                  isCodUnpaidDelivery) ...[
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 8,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.crema.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: AppColors.crema.withValues(alpha: 0.45),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(
                                        Icons.delivery_dining_rounded,
                                        size: 16,
                                        color: AppColors.crema,
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: Text(
                                          'Cash on delivery — Collect ${peso(order.total)} on delivery',
                                          style: GoogleFonts.figtree(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                            color: isDark
                                                ? const Color(0xFFF4C58C)
                                                : const Color(0xFF5C3409),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                              ],

                              if (order.status == OrderStatus.cancelled) ...[
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: AppColors.bad.withValues(alpha: 0.08),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color:
                                          AppColors.bad.withValues(alpha: 0.3),
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Cancelled by ${(order.cancelledByRole ?? 'customer').toUpperCase()}${(order.cancelReason ?? '').trim().isNotEmpty ? ': ${order.cancelReason}' : ''}',
                                        style: GoogleFonts.figtree(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.bad,
                                        ),
                                      ),
                                      if (order.refundStatus !=
                                              RefundStatus.none ||
                                          order.paymentStatus ==
                                              PaymentStatus.refunded)
                                        Text(
                                          order.isRefundCompleted
                                              ? 'Refunded ${peso(order.refundAmount ?? order.total)}'
                                              : (order.refundStatus ==
                                                      RefundStatus.failed
                                                  ? 'Refund FAILED — Admin attention needed'
                                                  : 'Refund Pending'),
                                          style: GoogleFonts.figtree(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w700,
                                            color: order.refundStatus ==
                                                    RefundStatus.failed
                                                ? AppColors.bad
                                                : AppColors.ok,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                              if (order.status != OrderStatus.cancelled)
                                // Contextual Action Buttons (single row on wide viewports, stacked on mobile)
                                LayoutBuilder(
                                builder: (context, constraints) {
                                  Widget? primaryAction;
                                  if (order.status == OrderStatus.received) {
                                    primaryAction = BrandButton(
                                      label: 'Start Preparing',
                                      isLoading: isAdvancing,
                                      onPressed: needsPrepayBeforePrep
                                          ? () {
                                              ScaffoldMessenger.of(context)
                                                ..removeCurrentSnackBar()
                                                ..showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      order.payment.isOnlinePayment
                                                          ? 'Cannot prepare unpaid order. Awaiting ${order.payment.label} payment or collect cash.'
                                                          : 'Cannot prepare unpaid order. Confirm payment via Receive Cash first.',
                                                    ),
                                                    backgroundColor:
                                                        Colors.orange.shade800,
                                                  ),
                                                );
                                            }
                                          : () => _advanceOrderStatus(
                                                context,
                                                order.id,
                                                OrderStatus.preparing,
                                              ),
                                    );
                                  } else if (order.status == OrderStatus.preparing) {
                                    primaryAction = BrandButton(
                                      label: 'Mark as Ready',
                                      isLoading: isAdvancing,
                                      onPressed: () => _advanceOrderStatus(
                                        context,
                                        order.id,
                                        OrderStatus.ready,
                                      ),
                                    );
                                  } else if (order.status == OrderStatus.ready &&
                                      order.type != OrderType.delivery) {
                                    primaryAction = BrandButton(
                                      label: 'Mark as Handed Off',
                                      isLoading: isAdvancing,
                                      onPressed: () => _advanceOrderStatus(
                                        context,
                                        order.id,
                                        OrderStatus.completed,
                                      ),
                                    );
                                  } else if ((order.status == OrderStatus.ready ||
                                          order.status ==
                                              OrderStatus.outForDelivery) &&
                                      order.type == OrderType.delivery) {
                                    primaryAction = Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 11,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.ok
                                            .withValues(alpha: 0.12),
                                        borderRadius:
                                            BorderRadius.circular(14),
                                        border: Border.all(
                                          color: AppColors.ok
                                              .withValues(alpha: 0.35),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          const Icon(
                                            Icons.delivery_dining_rounded,
                                            size: 17,
                                            color: AppColors.ok,
                                          ),
                                          const SizedBox(width: 6),
                                          Flexible(
                                            child: Text(
                                              order.status ==
                                                      OrderStatus.outForDelivery
                                                  ? 'Out for delivery${(order.driverName ?? '').trim().isNotEmpty ? ' with ${order.driverName}' : ''}'
                                                  : ((order.driverName ?? '')
                                                          .trim()
                                                          .isNotEmpty
                                                      ? 'Assigned to ${order.driverName} — Awaiting Pickup'
                                                      : 'Awaiting Rider Pickup'),
                                              style: GoogleFonts.figtree(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w700,
                                                color: AppColors.ok,
                                              ),
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }

                                  final secondaryActions = <Widget>[
                                    if (order.status == OrderStatus.received ||
                                        order.status == OrderStatus.preparing)
                                      GhostButton(
                                        label: 'Cancel',
                                        onPressed: () =>
                                            _cancelOrderFromKds(context, order),
                                      ),
                                    if (isUnpaid &&
                                        order.status !=
                                            OrderStatus.outForDelivery &&
                                        (!isCodUnpaidDelivery ||
                                            order.status ==
                                                OrderStatus.preparing ||
                                            order.status == OrderStatus.ready))
                                      GhostButton(
                                        label: 'Receive Cash',
                                        icon: Icons.point_of_sale_rounded,
                                        onPressed: () =>
                                            _showCashierDrawer(context, order),
                                      ),
                                  ];

                                  if (constraints.maxWidth >= 420) {
                                    return Row(
                                      children: [
                                        if (primaryAction != null)
                                          Expanded(child: primaryAction),
                                        for (final action in secondaryActions) ...[
                                          const SizedBox(width: 8),
                                          action,
                                        ],
                                      ],
                                    );
                                  }

                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      if (primaryAction != null) primaryAction,
                                      if (secondaryActions.isNotEmpty) ...[
                                        const SizedBox(height: 8),
                                        Wrap(
                                          spacing: 8,
                                          runSpacing: 8,
                                          children: secondaryActions,
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ],
                          ),
                        );
                      },
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatPill(String label, int count, Color col, String filterKey) {
    final isSel = _selectedFilter == filterKey;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _selectedFilter = filterKey),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isSel ? col.withValues(alpha: 0.18) : col.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: isSel ? col : col.withValues(alpha: 0.3)),
          ),
          child: Column(
            children: [
              Text(
                '$count',
                style: GoogleFonts.figtree(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: col,
                ),
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: GoogleFonts.figtree(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: col,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
