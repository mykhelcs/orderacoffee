import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/core/constants.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'brand_button.dart';
import 'ghost_button.dart';
import 'status_badge.dart';

class OrderCard extends StatefulWidget {
  const OrderCard({
    super.key,
    required this.order,
    this.onTap,
    this.onTrack,
    this.onReorder,
    this.onAdvance,
    this.onMarkPaid,
    this.onCancel,
    this.onUpdateRiderGps,
    this.isStaffView = false,
  });

  final Order order;
  final VoidCallback? onTap;
  final VoidCallback? onTrack;
  final VoidCallback? onReorder;
  final VoidCallback? onAdvance;
  final VoidCallback? onMarkPaid;
  final VoidCallback? onCancel;
  final VoidCallback? onUpdateRiderGps;
  final bool isStaffView;

  @override
  State<OrderCard> createState() => _OrderCardState();
}

class _OrderCardState extends State<OrderCard> {
  bool _itemsExpanded = false;

  String _itemsSummary() {
    final order = widget.order;
    if (!widget.isStaffView) {
      if (order.items.isEmpty) return '';
      final first = order.items.first;
      return '${first.qty}x ${first.name}';
    }
    return order.items.map((i) {
      final custom = i.customizationSummary;
      final noteStr = i.note.isNotEmpty ? ' [Note: ${i.note}]' : '';
      return custom.isNotEmpty
          ? '${i.qty}x ${i.name} ($custom)$noteStr'
          : '${i.qty}x ${i.name}$noteStr';
    }).join('\n');
  }

  String? _nextStatusValue() => widget.order.nextWorkflowStatus?.value;

  int get _activeStepIndex {
    final order = widget.order;
    if (order.type == OrderType.delivery) {
      return switch (order.status) {
        OrderStatus.received => 0,
        OrderStatus.preparing => 1,
        OrderStatus.ready => 2,
        OrderStatus.outForDelivery => 3,
        OrderStatus.completed => 4,
        OrderStatus.cancelled => -1,
      };
    }
    return switch (order.status) {
      OrderStatus.received => 0,
      OrderStatus.preparing => 1,
      OrderStatus.ready => 2,
      OrderStatus.outForDelivery => 2,
      OrderStatus.completed => 3,
      OrderStatus.cancelled => -1,
    };
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final isStaffView = widget.isStaffView;
    final onAdvance = widget.onAdvance;
    final onMarkPaid = widget.onMarkPaid;
    final onCancel = widget.onCancel;
    final onUpdateRiderGps = widget.onUpdateRiderGps;
    final onTrack = widget.onTrack;
    final onReorder = widget.onReorder;
    final onTap = widget.onTap;

    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final pillBg = isDark ? const Color(0xFF3A2F30) : const Color(0xFFF3ECE4);

    final typeDescription = switch (order.type) {
      OrderType.dineIn => 'Dine-In • ${order.tableNo ?? 'Open Seating'}',
      OrderType.delivery =>
        order.address != null && order.address!.isNotEmpty
            ? 'Delivery • ${order.address}'
            : 'Delivery',
      OrderType.pickup =>
        'Pickup • ${order.pickupTime ?? 'ASAP'}',
    };

    final nextLabel = _nextStatusValue();
    final isPendingPayment = order.status == OrderStatus.received &&
        order.paymentStatus != PaymentStatus.paid;
    final formattedDate = order.createdAt != null
        ? DateFormat('MMM d, h:mm a').format(order.createdAt!)
        : null;
    final isActive = order.status == OrderStatus.received ||
        order.status == OrderStatus.preparing ||
        order.status == OrderStatus.ready ||
        order.status == OrderStatus.outForDelivery;
    final showBelowMore = !isStaffView && order.extraItemCount > 0;

    final cardContent = Container(
      key: Key('order_card_container_${order.id}'),
      margin: showBelowMore ? EdgeInsets.zero : const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isActive && !isStaffView
              ? AppColors.crema.withValues(alpha: 0.45)
              : lineCol,
          width: isActive && !isStaffView ? 1.3 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isStaffView) ...[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    order.userName.trim().isNotEmpty
                        ? order.userName
                        : 'Customer',
                    style: GoogleFonts.playfairDisplay(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: inkCol,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                StatusBadge(
                  status: order.status,
                  isPendingPayment: isPendingPayment,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              '${_itemsSummary()}\n$typeDescription • ${order.payment.label} (${order.paymentStatus.name.toUpperCase()}) • ${peso(order.total)}',
              style: GoogleFonts.figtree(
                fontSize: 13,
                color: muteCol,
                height: 1.4,
              ),
            ),
            if ((order.note ?? '').isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                'Order Note: ${order.note}',
                style: GoogleFonts.figtree(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: AppColors.crema,
                ),
              ),
            ],
              if (nextLabel != null && onAdvance != null) ...[
              const SizedBox(height: 12),
              BrandButton(
                label:
                    'Mark as ${(kOrderLabels[nextLabel] ?? nextLabel).toLowerCase()}',
                onPressed: onAdvance,
              ),
            ],
            if ((onMarkPaid != null &&
                    order.paymentStatus != PaymentStatus.paid &&
                    order.status != OrderStatus.cancelled) ||
                (onCancel != null && order.status == OrderStatus.received) ||
                (onUpdateRiderGps != null &&
                    order.type == OrderType.delivery &&
                    (order.status == OrderStatus.ready ||
                        order.status == OrderStatus.outForDelivery))) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (onMarkPaid != null &&
                      order.paymentStatus != PaymentStatus.paid &&
                      order.status != OrderStatus.cancelled)
                    GhostButton(
                      label: 'Mark Paid',
                      icon: Icons.payments_outlined,
                      onPressed: onMarkPaid,
                    ),
                  if (onCancel != null && order.status == OrderStatus.received)
                    GhostButton(
                      label: 'Cancel order',
                      onPressed: onCancel,
                    ),
                  if (onUpdateRiderGps != null &&
                      order.type == OrderType.delivery &&
                      (order.status == OrderStatus.ready ||
                          order.status == OrderStatus.outForDelivery))
                    GhostButton(
                      label: 'Advance Rider GPS',
                      icon: Icons.delivery_dining_rounded,
                      onPressed: onUpdateRiderGps,
                    ),
                ],
              ),
            ],
          ] else ...[
            // Customer Tier 2: Order ID pill + Timestamp + Semantic Status Badge
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: pillBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: lineCol),
                  ),
                  child: Text(
                    order.shortCode,
                    style: GoogleFonts.jetBrainsMono(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                      color: isDark ? AppColors.brandDark : AppColors.brandLight,
                    ),
                  ),
                ),
                if (formattedDate != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      formattedDate,
                      style: GoogleFonts.figtree(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: muteCol,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ] else
                  const Spacer(),
                const SizedBox(width: 8),
                StatusBadge(
                  status: order.status,
                  customLabel: order.customerStatusLabel,
                  isPendingPayment: isPendingPayment,
                ),
              ],
            ),
            const SizedBox(height: 10),
            // Customer Tier 1: Clean Primary Item Title (without inline "+ N more")
            Text(
              order.primaryItemTitle,
              style: GoogleFonts.playfairDisplay(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: inkCol,
                height: 1.2,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 4),
            // Customer Tier 3: Fulfillment & Items Metadata in Clean Body Font
            Text(
              typeDescription,
              style: GoogleFonts.figtree(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: muteCol,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 3),
            Text(
              _itemsSummary(),
              style: GoogleFonts.figtree(
                fontSize: 13,
                color: inkCol.withValues(alpha: 0.8),
                height: 1.35,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (isActive) ...[
              const SizedBox(height: 10),
              _CompactStepStrip(
                activeIndex: _activeStepIndex,
                isDelivery: order.type == OrderType.delivery,
              ),
            ],
            const SizedBox(height: 12),
            Divider(height: 1, color: lineCol),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${order.payment.label} • ${order.paymentStatus.value.toUpperCase()}',
                        style: GoogleFonts.figtree(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: order.paymentStatus == PaymentStatus.paid
                              ? AppColors.ok
                              : muteCol,
                        ),
                      ),
                      Text(
                        peso(order.total),
                        style: GoogleFonts.figtree(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: inkCol,
                        ),
                      ),
                    ],
                  ),
                ),
                if (onTrack != null && isActive)
                  GhostButton(
                    label: 'Track',
                    icon: Icons.near_me_outlined,
                    onPressed: onTrack,
                  ),
                if (onTrack != null && isActive && onReorder != null)
                  const SizedBox(width: 8),
                if (onReorder != null)
                  GhostButton(
                    label: 'Reorder',
                    icon: Icons.refresh_rounded,
                    onPressed: onReorder,
                  ),
              ],
            ),
          ],
        ],
      ),
    );

    final interactiveCard = onTap != null
        ? InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(18),
            child: cardContent,
          )
        : cardContent;

    if (!showBelowMore) {
      return interactiveCard;
    }

    final extraItems = order.items.skip(1).toList();
    final extraCount = order.extraItemCount;
    final moreLabel =
        '+ $extraCount more ${extraCount == 1 ? 'item' : 'items'}';
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          interactiveCard,
          const SizedBox(height: 6),
          if (_itemsExpanded)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              decoration: BoxDecoration(
                color: pillBg.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: lineCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final item in extraItems) ...[
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${item.qty}x ${item.name}',
                            style: GoogleFonts.figtree(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: inkCol,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          peso(item.total),
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: muteCol,
                          ),
                        ),
                      ],
                    ),
                    if (item.customizationSummary.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          item.customizationSummary,
                          style: GoogleFonts.figtree(
                            fontSize: 11.5,
                            color: muteCol,
                          ),
                        ),
                      ),
                    const SizedBox(height: 6),
                  ],
                  Align(
                    alignment: Alignment.centerRight,
                    child: InkWell(
                      key: Key('order_more_items_${order.id}'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () =>
                          setState(() => _itemsExpanded = !_itemsExpanded),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Show less',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: brandCol,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.keyboard_arrow_up_rounded,
                              size: 16,
                              color: brandCol,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Align(
              alignment: Alignment.centerRight,
              child: InkWell(
                key: Key('order_more_items_${order.id}'),
                borderRadius: BorderRadius.circular(12),
                onTap: () => setState(() => _itemsExpanded = !_itemsExpanded),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: pillBg,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: lineCol),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        moreLabel,
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: brandCol,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 16,
                        color: brandCol,
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _CompactStepStrip extends StatelessWidget {
  const _CompactStepStrip({
    required this.activeIndex,
    this.isDelivery = false,
  });

  final int activeIndex;
  final bool isDelivery;

  static const _pickupLabels = ['Received', 'Preparing', 'Ready', 'Done'];
  static const _deliveryLabels = [
    'Received',
    'Preparing',
    'Ready',
    'On Way',
    'Done',
  ];

  @override
  Widget build(BuildContext context) {
    final labels = isDelivery ? _deliveryLabels : _pickupLabels;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final activeCol = isDark ? AppColors.brandDark : AppColors.brandLight;
    final inactiveCol = isDark ? AppColors.lineDark : AppColors.lineLight;

    return Row(
      children: List.generate(labels.length, (idx) {
        final reached = idx <= activeIndex;
        return Expanded(
          child: Padding(
            padding: EdgeInsets.only(right: idx == labels.length - 1 ? 0 : 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 4,
                  decoration: BoxDecoration(
                    color: reached ? activeCol : inactiveCol,
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                const SizedBox(height: 4),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    labels[idx],
                    style: GoogleFonts.figtree(
                      fontSize: 10.5,
                      fontWeight: reached ? FontWeight.w700 : FontWeight.w500,
                      color: reached
                          ? activeCol
                          : (isDark ? AppColors.muteDark : AppColors.muteLight),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      }),
    );
  }
}
