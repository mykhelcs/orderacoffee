import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/analytics_aggregator.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';

class AdminSalesChart extends StatelessWidget {
  const AdminSalesChart({
    super.key,
    required this.orders,
    this.period = AnalyticsPeriod.weekly,
    this.buckets,
  });

  final List<Order> orders;
  final AnalyticsPeriod period;
  final List<SalesChartBucket>? buckets;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final brandCol = isDark ? AppColors.brandDark : AppColors.brandLight;

    final resolvedBuckets = buckets ??
        AnalyticsAggregator.summarize(orders, period: period).buckets;

    double maxVal = 100.0;
    for (final b in resolvedBuckets) {
      if (b.revenue > maxVal) {
        maxVal = b.revenue;
      }
    }

    Widget buildBarColumn(SalesChartBucket b) {
      final heightFactor = (b.revenue / maxVal).clamp(0.06, 1.0);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (b.revenue > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    '₱${b.revenue.toStringAsFixed(0)}',
                    maxLines: 1,
                    style: GoogleFonts.figtree(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      color: brandCol,
                    ),
                  ),
                ),
              ),
            Expanded(
              child: Align(
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  heightFactor: heightFactor,
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: b.revenue > 0
                            ? [brandCol, brandCol.withValues(alpha: 0.65)]
                            : [
                                lineCol.withValues(alpha: 0.4),
                                lineCol.withValues(alpha: 0.7),
                              ],
                      ),
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(6),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              b.label,
              style: GoogleFonts.figtree(
                fontSize: 9.5,
                fontWeight: FontWeight.w600,
                color: muteCol,
              ),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      );
    }

    final useScrollable = resolvedBuckets.length > 7;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: lineCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  period.chartTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: GoogleFonts.playfairDisplay(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: inkCol,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: brandCol.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  period.badgeLabel,
                  style: GoogleFonts.figtree(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: brandCol,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),

          // Bar Chart Canvas
          SizedBox(
            height: 150,
            child: useScrollable
                ? SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: resolvedBuckets
                          .map(
                            (b) => SizedBox(
                              width: 46,
                              child: buildBarColumn(b),
                            ),
                          )
                          .toList(),
                    ),
                  )
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: resolvedBuckets
                        .map((b) => Expanded(child: buildBarColumn(b)))
                        .toList(),
                  ),
          ),
        ],
      ),
    );
  }
}

class AdminCategoryDistributionChart extends StatelessWidget {
  const AdminCategoryDistributionChart({
    super.key,
    required this.orders,
  });

  final List<Order> orders;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;

    final categoryTotals = <String, double>{
      'Hot Coffee': 0.0,
      'Iced Coffee': 0.0,
      'Non-Coffee': 0.0,
      'Pastries': 0.0,
      'Merch': 0.0,
    };

    double grandTotal = 0.0;
    for (final order in orders) {
      if (order.status == OrderStatus.cancelled) continue;
      for (final item in order.items) {
        final cat = item.name.toLowerCase().contains('iced') ||
                item.name.toLowerCase().contains('cold')
            ? 'Iced Coffee'
            : item.name.toLowerCase().contains('matcha') ||
                    item.name.toLowerCase().contains('chocolate') ||
                    item.name.toLowerCase().contains('tea')
                ? 'Non-Coffee'
                : item.name.toLowerCase().contains('croissant') ||
                        item.name.toLowerCase().contains('cookie') ||
                        item.name.toLowerCase().contains('cake')
                    ? 'Pastries'
                    : 'Hot Coffee';

        categoryTotals[cat] = (categoryTotals[cat] ?? 0.0) + item.total;
        grandTotal += item.total;
      }
    }

    final colors = {
      'Hot Coffee': const Color(0xFF8B5A2B),
      'Iced Coffee': const Color(0xFFD4A373),
      'Non-Coffee': const Color(0xFF4E8752),
      'Pastries': const Color(0xFFE29578),
      'Merch': const Color(0xFF6C757D),
    };

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: lineCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Sales by Menu Category',
            style: GoogleFonts.playfairDisplay(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: inkCol,
            ),
          ),
          const SizedBox(height: 14),
          ...categoryTotals.entries.map((entry) {
            final cat = entry.key;
            final amount = entry.value;
            final pct = grandTotal > 0 ? (amount / grandTotal) : 0.0;
            final catCol = colors[cat] ?? Colors.brown;

            return Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          cat,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: inkCol,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${peso(amount)} (${(pct * 100).toStringAsFixed(0)}%)',
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: catCol,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(99),
                    child: LinearProgressIndicator(
                      value: pct > 0 ? pct : 0.02,
                      minHeight: 7,
                      backgroundColor: isDark
                          ? const Color(0xFF332725)
                          : const Color(0xFFEFE8E1),
                      valueColor: AlwaysStoppedAnimation<Color>(catCol),
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }
}

class AdminOrderStatusDistributionChart extends StatelessWidget {
  const AdminOrderStatusDistributionChart({
    super.key,
    required this.orders,
  });

  final List<Order> orders;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;

    final receivedCount = orders.where((o) => o.status == OrderStatus.received).length;
    final preparingCount = orders.where((o) => o.status == OrderStatus.preparing).length;
    final readyCount = orders
        .where((o) =>
            o.status == OrderStatus.ready ||
            o.status == OrderStatus.outForDelivery)
        .length;
    final completedCount = orders.where((o) => o.status == OrderStatus.completed).length;
    final cancelledCount = orders.where((o) => o.status == OrderStatus.cancelled).length;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: lineCol),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Fulfillment Status Distribution',
            style: GoogleFonts.playfairDisplay(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: inkCol,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _buildStatusPill('Received', receivedCount, const Color(0xFFD4A373)),
              const SizedBox(width: 6),
              _buildStatusPill('Preparing', preparingCount, const Color(0xFFE29578)),
              const SizedBox(width: 6),
              _buildStatusPill('Ready', readyCount, const Color(0xFF2A9D8F)),
              const SizedBox(width: 6),
              _buildStatusPill('Done', completedCount, const Color(0xFF457B9D)),
              const SizedBox(width: 6),
              _buildStatusPill('Cancelled', cancelledCount, AppColors.bad),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStatusPill(String label, int count, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Column(
          children: [
            Text(
              '$count',
              style: GoogleFonts.figtree(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                color: color,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: GoogleFonts.figtree(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: color,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }
}
