import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/core/constants.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/features/admin/admin_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/cancel_order_dialog.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/status_badge.dart';

class OrderDetailsModal extends ConsumerStatefulWidget {
  const OrderDetailsModal({
    super.key,
    required this.order,
  });

  final Order order;

  static Future<void> show(BuildContext context, Order order) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => OrderDetailsModal(order: order),
    );
  }

  @override
  ConsumerState<OrderDetailsModal> createState() => _OrderDetailsModalState();
}

class _OrderDetailsModalState extends ConsumerState<OrderDetailsModal> {
  late Order _currentOrder;

  @override
  void initState() {
    super.initState();
    _currentOrder = widget.order;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    final liveOrder =
        ref.watch(singleOrderStreamProvider(widget.order.id)).valueOrNull;
    final activeOrder = liveOrder ?? _currentOrder;
    _currentOrder = activeOrder;

    final nextStatus = activeOrder.nextWorkflowStatus;
    final dateStr = activeOrder.createdAt != null
        ? DateFormat('MMMM d, y • h:mm a').format(activeOrder.createdAt!)
        : 'Recently placed';

    final displayName = activeOrder.userName.trim().isNotEmpty
        ? activeOrder.userName
        : 'Customer';

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.5,
      maxChildSize: 0.95,
      builder: (context, scrollController) {
        return Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            border: Border.all(color: lineCol),
          ),
          child: Column(
            children: [
              // Drag handle
              Center(
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 12),
                  width: 44,
                  height: 4.5,
                  decoration: BoxDecoration(
                    color: lineCol,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
              ),

              // Modal Header
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: GoogleFonts.playfairDisplay(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                              color: inkCol,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            dateStr,
                            style: GoogleFonts.figtree(
                              fontSize: 12.5,
                              color: muteCol,
                            ),
                          ),
                        ],
                      ),
                    ),
                    StatusBadge(status: _currentOrder.status),
                    const SizedBox(width: 8),
                    IconButton(
                      icon: Icon(Icons.close_rounded, color: muteCol),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),
              const Divider(height: 24),

              // Scrollable Order Details
              Expanded(
                child: ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    // Order Type Banner
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: brandCol.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: brandCol.withValues(alpha: 0.3)),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _currentOrder.type == OrderType.delivery
                                ? Icons.delivery_dining_rounded
                                : _currentOrder.type == OrderType.dineIn
                                    ? Icons.table_restaurant_rounded
                                    : Icons.storefront_rounded,
                            color: brandCol,
                            size: 22,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _currentOrder.type == OrderType.delivery
                                      ? 'Delivery Order'
                                      : _currentOrder.type == OrderType.dineIn
                                          ? 'Dine-In • Table ${_currentOrder.tableNo ?? '-'}'
                                          : 'Pick-Up Order',
                                  style: GoogleFonts.figtree(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: inkCol,
                                  ),
                                ),
                                if (_currentOrder.address != null &&
                                    _currentOrder.address!.isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Text(
                                      _currentOrder.address!,
                                      style: GoogleFonts.figtree(
                                        fontSize: 12,
                                        color: muteCol,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),

                    // Driver Synchronization Info (single-driver automatic queue)
                    if (_currentOrder.type == OrderType.delivery) ...[
                      const SizedBox(height: 14),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF261E1C) : const Color(0xFFF9F5F1),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: lineCol),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 18,
                              backgroundColor: const Color(0xFFD4A373).withValues(alpha: 0.2),
                              child: const Icon(Icons.two_wheeler_rounded, size: 20, color: Color(0xFFD4A373)),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _currentOrder.status == OrderStatus.outForDelivery
                                        ? 'Driver: ${(_currentOrder.driverName ?? '').isNotEmpty ? _currentOrder.driverName : 'Active Driver'}'
                                        : _currentOrder.status == OrderStatus.completed
                                            ? 'Driver: ${(_currentOrder.driverName ?? '').isNotEmpty ? _currentOrder.driverName : 'Delivery Partner'}'
                                            : _currentOrder.status == OrderStatus.ready
                                                ? 'Available on Driver Dashboard'
                                                : 'Single-Driver Delivery Queue',
                                    style: GoogleFonts.figtree(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                      color: inkCol,
                                    ),
                                  ),
                                  Text(
                                    _currentOrder.status == OrderStatus.outForDelivery
                                        ? 'Picked up — Out for delivery'
                                        : _currentOrder.status == OrderStatus.completed
                                            ? 'Delivered to customer'
                                            : _currentOrder.status == OrderStatus.ready
                                                ? 'Ready for driver to pick up & start delivery'
                                                : 'Auto-appears on Driver Dashboard once Ready',
                                    style: GoogleFonts.figtree(fontSize: 11.5, color: muteCol),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 18),

                    // Items List Header
                    Text(
                      'Items Ordered (${_currentOrder.items.length})',
                      style: GoogleFonts.playfairDisplay(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: inkCol,
                      ),
                    ),
                    const SizedBox(height: 8),

                    // Items breakdown
                    ..._currentOrder.items.map((item) {
                      final custom = item.customizationSummary;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: isDark ? const Color(0xFF2B2220) : Colors.white,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: lineCol),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${item.qty}x ${item.name}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: GoogleFonts.figtree(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: inkCol,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  peso(item.total),
                                  style: GoogleFonts.figtree(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 14,
                                    color: brandCol,
                                  ),
                                ),
                              ],
                            ),
                            if (custom.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                custom,
                                style: GoogleFonts.figtree(
                                  fontSize: 12,
                                  color: muteCol,
                                ),
                              ),
                            ],
                            if (item.note.isNotEmpty) ...[
                              const SizedBox(height: 3),
                              Text(
                                'Note: ${item.note}',
                                style: GoogleFonts.figtree(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.crema,
                                ),
                              ),
                            ],
                          ],
                        ),
                      );
                    }),

                    if ((_currentOrder.note ?? '').isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: Colors.amber.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.note_alt_outlined, size: 18, color: Colors.amber),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                'Order Note: ${_currentOrder.note}',
                                style: GoogleFonts.figtree(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: inkCol,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],

                    const SizedBox(height: 16),

                    // Financial Summary Box
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xFF261E1C) : const Color(0xFFFBF8F5),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: lineCol),
                      ),
                      child: Column(
                        children: [
                          _buildSummaryRow('Subtotal', peso(_currentOrder.computedSubtotal), inkCol, muteCol),
                          if (_currentOrder.deliveryFee > 0)
                            _buildSummaryRow('Delivery Fee', peso(_currentOrder.deliveryFee), inkCol, muteCol),
                          if (_currentOrder.discount > 0)
                            _buildSummaryRow('Discount', '-${peso(_currentOrder.discount)}', Colors.green, muteCol),
                          const Divider(height: 16),
                          _buildSummaryRow(
                            'Total Amount',
                            peso(_currentOrder.total),
                            brandCol,
                            inkCol,
                            isBold: true,
                            fontSize: 16,
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'Payment: ${_currentOrder.payment.label}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.figtree(fontSize: 12, color: muteCol),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: _currentOrder.paymentStatus == PaymentStatus.paid
                                      ? Colors.green.withValues(alpha: 0.15)
                                      : Colors.orange.withValues(alpha: 0.15),
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  _currentOrder.paymentStatus.name.toUpperCase(),
                                  style: GoogleFonts.figtree(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: _currentOrder.paymentStatus == PaymentStatus.paid
                                        ? Colors.green
                                        : Colors.orange[800],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                  ],
                ),
              ),

              // Bottom Actions
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                decoration: BoxDecoration(
                  color: cardBg,
                  border: Border(top: BorderSide(color: lineCol)),
                ),
                child: SafeArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_currentOrder.paymentStatus != PaymentStatus.paid &&
                          _currentOrder.status != OrderStatus.cancelled) ...[
                        GhostButton(
                          label: 'Mark Payment Paid',
                          icon: Icons.payments_outlined,
                          onPressed: () async {
                            try {
                              await ref
                                  .read(adminProvider)
                                  .markOrderPaid(_currentOrder.id);
                              if (mounted) {
                                setState(() {
                                  _currentOrder = _currentOrder.copyWith(
                                    paymentStatus: PaymentStatus.paid,
                                  );
                                });
                              }
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text('Payment marked as PAID!'),
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('$e')),
                                );
                              }
                            }
                          },
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (nextStatus != null)
                        BrandButton(
                          label: 'Advance to ${kOrderLabels[nextStatus.value] ?? nextStatus.value}',
                          onPressed: () async {
                            try {
                              await ref.read(adminProvider).advanceOrder(_currentOrder.id, nextStatus);
                              if (mounted) {
                                setState(() {
                                  _currentOrder = _currentOrder.copyWith(
                                    status: nextStatus,
                                    paymentStatus: nextStatus == OrderStatus.completed
                                        ? PaymentStatus.paid
                                        : _currentOrder.paymentStatus,
                                  );
                                });
                              }
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'Order advanced to ${nextStatus.value}',
                                    ),
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('$e')),
                                );
                              }
                            }
                          },
                        ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (_currentOrder.canStaffCancel)
                            Expanded(
                              child: GhostButton(
                                label: 'Cancel Order',
                                onPressed: () async {
                                  final reason = await showCancelOrderDialog(
                                    context,
                                    order: _currentOrder,
                                    isStaffOrAdmin: true,
                                  );
                                  if (reason == null) return;
                                  try {
                                    final res = await ref
                                        .read(adminProvider)
                                        .cancelOrder(
                                          _currentOrder.id,
                                          cancelReason: reason,
                                        );
                                    if (mounted) {
                                      setState(() {
                                        _currentOrder = res.order;
                                      });
                                    }
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            res.refundProcessed
                                                ? 'Order cancelled & refunded ${peso(res.refundAmount ?? _currentOrder.total)}.'
                                                : 'Order cancelled.',
                                          ),
                                        ),
                                      );
                                      Navigator.pop(context);
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text('Unable to cancel order: $e'),
                                        ),
                                      );
                                    }
                                  }
                                },
                              ),
                            )
                          else if (_currentOrder.status == OrderStatus.cancelled &&
                              _currentOrder.refundStatus == RefundStatus.failed)
                            Expanded(
                              child: GhostButton(
                                label: 'Retry Refund',
                                icon: Icons.currency_exchange_rounded,
                                onPressed: () async {
                                  try {
                                    final res = await ref
                                        .read(adminProvider)
                                        .retryRefund(_currentOrder.id);
                                    if (mounted) {
                                      setState(() => _currentOrder = res.order);
                                    }
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            res.refundProcessed
                                                ? 'Refund of ${peso(res.refundAmount ?? _currentOrder.total)} completed.'
                                                : 'Refund retry failed.',
                                          ),
                                        ),
                                      );
                                    }
                                  } catch (e) {
                                    if (context.mounted) {
                                      ScaffoldMessenger.of(context).showSnackBar(
                                        SnackBar(content: Text('$e')),
                                      );
                                    }
                                  }
                                },
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildSummaryRow(
    String label,
    String value,
    Color valCol,
    Color labelCol, {
    bool isBold = false,
    double fontSize = 13,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2.5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.figtree(
                fontSize: fontSize,
                fontWeight: isBold ? FontWeight.w700 : FontWeight.w500,
                color: labelCol,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            value,
            style: GoogleFonts.figtree(
              fontSize: fontSize,
              fontWeight: isBold ? FontWeight.w800 : FontWeight.w600,
              color: valCol,
            ),
          ),
        ],
      ),
    );
  }
}
