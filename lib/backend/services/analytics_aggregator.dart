import 'package:orderacoffee/backend/models/order.dart';

/// Supported time-period filters for the Admin Financial Overview & Analytics dashboard.
enum AnalyticsPeriod {
  weekly,
  monthly,
  annually;

  String get label => switch (this) {
        AnalyticsPeriod.weekly => 'Weekly',
        AnalyticsPeriod.monthly => 'Monthly',
        AnalyticsPeriod.annually => 'Annually',
      };

  String get revenueCardTitle => switch (this) {
        AnalyticsPeriod.weekly => 'Weekly Revenue',
        AnalyticsPeriod.monthly => 'Monthly Revenue',
        AnalyticsPeriod.annually => 'Annual Revenue',
      };

  String get chartTitle => switch (this) {
        AnalyticsPeriod.weekly => 'Weekly Revenue & Demand',
        AnalyticsPeriod.monthly => 'Monthly Revenue & Demand',
        AnalyticsPeriod.annually => 'Annual Revenue & Demand',
      };

  String get badgeLabel => switch (this) {
        AnalyticsPeriod.weekly => 'Last 7 Days',
        AnalyticsPeriod.monthly => 'This Month',
        AnalyticsPeriod.annually => 'This Year',
      };
}

class SalesChartBucket {
  const SalesChartBucket({
    required this.label,
    required this.revenue,
    required this.orderCount,
  });

  final String label;
  final double revenue;
  final int orderCount;
}

class TopSellingItemStat {
  const TopSellingItemStat({
    required this.itemId,
    required this.name,
    required this.qty,
    required this.revenue,
  });

  final String itemId;
  final String name;
  final int qty;
  final double revenue;
}

class AnalyticsSummary {
  const AnalyticsSummary({
    required this.period,
    required this.filteredOrders,
    required this.completedOrders,
    required this.revenue,
    required this.averageOrderValue,
    required this.completedCount,
    required this.cancelledCount,
    required this.activeInQueueCount,
    required this.buckets,
    required this.topSellingItems,
  });

  final AnalyticsPeriod period;
  final List<Order> filteredOrders;
  final List<Order> completedOrders;
  final double revenue;
  final double averageOrderValue;
  final int completedCount;
  final int cancelledCount;
  final int activeInQueueCount;
  final List<SalesChartBucket> buckets;
  final List<TopSellingItemStat> topSellingItems;
}

/// Pure deterministic analytics aggregator for Weekly, Monthly, and Annual dashboards.
class AnalyticsAggregator {
  AnalyticsAggregator._();

  static const List<String> _weekdayLabels = [
    'Mon',
    'Tue',
    'Wed',
    'Thu',
    'Fri',
    'Sat',
    'Sun',
  ];

  static const List<String> _monthLabels = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  static DateTime _orderTimestamp(Order order, DateTime fallback) {
    return order.createdAt ?? order.updatedAt ?? fallback;
  }

  /// Returns inclusive lower bound for [period] relative to [now].
  static DateTime windowStart(AnalyticsPeriod period, DateTime now) {
    return switch (period) {
      AnalyticsPeriod.weekly => DateTime(now.year, now.month, now.day)
          .subtract(const Duration(days: 6)),
      AnalyticsPeriod.monthly => DateTime(now.year, now.month, 1),
      AnalyticsPeriod.annually => DateTime(now.year, 1, 1),
    };
  }

  /// Filters [allOrders] and calculates KPIs, time-series buckets, and top items.
  static AnalyticsSummary summarize(
    List<Order> allOrders, {
    required AnalyticsPeriod period,
    DateTime? now,
  }) {
    final refNow = now ?? DateTime.now();
    final start = windowStart(period, refNow);
    final endExclusive = DateTime(refNow.year, refNow.month, refNow.day)
        .add(const Duration(days: 1));

    final filteredOrders = <Order>[];
    for (final order in allOrders) {
      final ts = _orderTimestamp(order, refNow);
      if (!ts.isBefore(start) && ts.isBefore(endExclusive)) {
        filteredOrders.add(order);
      }
    }

    final completedOrders = filteredOrders
        .where((o) => o.status == OrderStatus.completed)
        .toList();
    final cancelledCount = filteredOrders
        .where((o) => o.status == OrderStatus.cancelled)
        .length;
    final activeInQueueCount = filteredOrders
        .where((o) =>
            o.status == OrderStatus.received ||
            o.status == OrderStatus.preparing ||
            o.status == OrderStatus.ready ||
            o.status == OrderStatus.outForDelivery)
        .length;

    final revenue =
        completedOrders.fold<double>(0.0, (sum, o) => sum + o.total);
    final aov =
        completedOrders.isNotEmpty ? revenue / completedOrders.length : 0.0;

    final buckets = _buildBuckets(
      filteredOrders: filteredOrders,
      period: period,
      now: refNow,
      start: start,
    );

    final topItems = _buildTopSellingItems(completedOrders);

    return AnalyticsSummary(
      period: period,
      filteredOrders: filteredOrders,
      completedOrders: completedOrders,
      revenue: revenue,
      averageOrderValue: aov,
      completedCount: completedOrders.length,
      cancelledCount: cancelledCount,
      activeInQueueCount: activeInQueueCount,
      buckets: buckets,
      topSellingItems: topItems,
    );
  }

  static List<SalesChartBucket> _buildBuckets({
    required List<Order> filteredOrders,
    required AnalyticsPeriod period,
    required DateTime now,
    required DateTime start,
  }) {
    switch (period) {
      case AnalyticsPeriod.weekly:
        final labels = List<String>.generate(7, (i) {
          final day = start.add(Duration(days: i));
          return _weekdayLabels[day.weekday - 1];
        });
        final revenues = List<double>.filled(7, 0.0);
        final counts = List<int>.filled(7, 0);
        for (final order in filteredOrders) {
          if (order.status == OrderStatus.cancelled) continue;
          final ts = _orderTimestamp(order, now);
          final orderDay = DateTime(ts.year, ts.month, ts.day);
          final idx = orderDay.difference(start).inDays;
          if (idx >= 0 && idx < 7) {
            revenues[idx] += order.total;
            counts[idx] += 1;
          }
        }
        return List<SalesChartBucket>.generate(
          7,
          (i) => SalesChartBucket(
            label: labels[i],
            revenue: revenues[i],
            orderCount: counts[i],
          ),
        );

      case AnalyticsPeriod.monthly:
        final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
        final weekCount = ((daysInMonth - 1) ~/ 7) + 1;
        final revenues = List<double>.filled(weekCount, 0.0);
        final counts = List<int>.filled(weekCount, 0);
        for (final order in filteredOrders) {
          if (order.status == OrderStatus.cancelled) continue;
          final ts = _orderTimestamp(order, now);
          final idx = ((ts.day - 1) ~/ 7).clamp(0, weekCount - 1);
          revenues[idx] += order.total;
          counts[idx] += 1;
        }
        return List<SalesChartBucket>.generate(
          weekCount,
          (i) => SalesChartBucket(
            label: 'Wk ${i + 1}',
            revenue: revenues[i],
            orderCount: counts[i],
          ),
        );

      case AnalyticsPeriod.annually:
        final revenues = List<double>.filled(12, 0.0);
        final counts = List<int>.filled(12, 0);
        for (final order in filteredOrders) {
          if (order.status == OrderStatus.cancelled) continue;
          final ts = _orderTimestamp(order, now);
          final idx = (ts.month - 1).clamp(0, 11);
          revenues[idx] += order.total;
          counts[idx] += 1;
        }
        return List<SalesChartBucket>.generate(
          12,
          (i) => SalesChartBucket(
            label: _monthLabels[i],
            revenue: revenues[i],
            orderCount: counts[i],
          ),
        );
    }
  }

  static List<TopSellingItemStat> _buildTopSellingItems(
    List<Order> completedOrders,
  ) {
    final qtyMap = <String, int>{};
    final nameMap = <String, String>{};
    final revMap = <String, double>{};

    for (final order in completedOrders) {
      for (final item in order.items) {
        final key = item.itemId.isNotEmpty ? item.itemId : item.name;
        qtyMap[key] = (qtyMap[key] ?? 0) + item.qty;
        nameMap[key] = item.name;
        revMap[key] = (revMap[key] ?? 0.0) + item.total;
      }
    }

    final sortedKeys = qtyMap.keys.toList()
      ..sort((a, b) {
        final qtyCmp = (qtyMap[b] ?? 0).compareTo(qtyMap[a] ?? 0);
        if (qtyCmp != 0) return qtyCmp;
        return (revMap[b] ?? 0.0).compareTo(revMap[a] ?? 0.0);
      });

    return sortedKeys
        .map(
          (k) => TopSellingItemStat(
            itemId: k,
            name: nameMap[k] ?? '',
            qty: qtyMap[k] ?? 0,
            revenue: revMap[k] ?? 0.0,
          ),
        )
        .toList();
  }
}
