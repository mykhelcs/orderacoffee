import 'package:flutter_test/flutter_test.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/analytics_aggregator.dart';

Order _makeOrder({
  required String id,
  required DateTime createdAt,
  required double total,
  OrderStatus status = OrderStatus.completed,
  String itemId = 'latte',
  String itemName = 'Spanish Latte',
  int qty = 1,
}) {
  return Order(
    id: id,
    userId: 'cust_1',
    userName: 'Test Customer',
    items: [
      OrderItem(
        itemId: itemId,
        name: itemName,
        qty: qty,
        unitPrice: total / qty,
      ),
    ],
    subtotal: total,
    total: total,
    type: OrderType.pickup,
    payment: PaymentMethod.card,
    paymentStatus: status == OrderStatus.completed
        ? PaymentStatus.paid
        : PaymentStatus.unpaid,
    status: status,
    createdAt: createdAt,
    updatedAt: createdAt,
  );
}

void main() {
  group('AnalyticsAggregator (Weekly / Monthly / Annually)', () {
    // Fixed reference date: Sunday, Dec 20, 2026
    final refNow = DateTime(2026, 12, 20, 14, 0);

    final orders = <Order>[
      // Within last 7 days (Dec 19) - Completed
      _makeOrder(
        id: 'ord_week_1',
        createdAt: DateTime(2026, 12, 19, 10, 0),
        total: 200,
        itemId: 'latte',
        itemName: 'Spanish Latte',
        qty: 2,
      ),
      // Within last 7 days (Dec 16) - Active in queue
      _makeOrder(
        id: 'ord_week_active',
        createdAt: DateTime(2026, 12, 16, 11, 0),
        total: 150,
        status: OrderStatus.preparing,
        itemId: 'mocha',
        itemName: 'Mocha',
        qty: 1,
      ),
      // Within current month (Dec 2, outside 7-day window) - Completed
      _makeOrder(
        id: 'ord_month_1',
        createdAt: DateTime(2026, 12, 2, 9, 0),
        total: 300,
        itemId: 'americano',
        itemName: 'Americano',
        qty: 3,
      ),
      // Within current month (Dec 5) - Cancelled
      _makeOrder(
        id: 'ord_month_cancel',
        createdAt: DateTime(2026, 12, 5, 13, 0),
        total: 120,
        status: OrderStatus.cancelled,
        itemId: 'mocha',
        itemName: 'Mocha',
        qty: 1,
      ),
      // Earlier in 2026 (May 10, outside December) - Completed
      _makeOrder(
        id: 'ord_year_1',
        createdAt: DateTime(2026, 5, 10, 15, 0),
        total: 500,
        itemId: 'croissant',
        itemName: 'Butter Croissant',
        qty: 5,
      ),
      // Previous year (Nov 2025) - Should be excluded from all 2026 views
      _makeOrder(
        id: 'ord_prev_year',
        createdAt: DateTime(2025, 11, 15, 10, 0),
        total: 999,
        itemId: 'old_item',
        itemName: 'Legacy Drink',
        qty: 4,
      ),
    ];

    test('Weekly summarizes rolling last 7 days with 7 daily buckets', () {
      final summary = AnalyticsAggregator.summarize(
        orders,
        period: AnalyticsPeriod.weekly,
        now: refNow,
      );

      expect(summary.completedCount, 1);
      expect(summary.cancelledCount, 0);
      expect(summary.activeInQueueCount, 1);
      expect(summary.revenue, 200.0);
      expect(summary.averageOrderValue, 200.0);
      expect(summary.buckets.length, 7);
      expect(summary.topSellingItems.length, 1);
      expect(summary.topSellingItems.first.name, 'Spanish Latte');
      expect(summary.topSellingItems.first.qty, 2);
    });

    test('Monthly summarizes current calendar month with weekly buckets', () {
      final summary = AnalyticsAggregator.summarize(
        orders,
        period: AnalyticsPeriod.monthly,
        now: refNow,
      );

      expect(summary.completedCount, 2);
      expect(summary.cancelledCount, 1);
      expect(summary.activeInQueueCount, 1);
      expect(summary.revenue, 500.0);
      expect(summary.averageOrderValue, 250.0);
      expect(summary.buckets.length, 5); // December has 31 days -> 5 week buckets
      expect(summary.buckets.first.label, 'Wk 1');
      expect(summary.topSellingItems.first.name, 'Americano');
      expect(summary.topSellingItems.first.qty, 3);
    });

    test('Annually summarizes current calendar year with 12 monthly buckets and excludes prior year', () {
      final summary = AnalyticsAggregator.summarize(
        orders,
        period: AnalyticsPeriod.annually,
        now: refNow,
      );

      expect(summary.completedCount, 3);
      expect(summary.cancelledCount, 1);
      expect(summary.activeInQueueCount, 1);
      expect(summary.revenue, 1000.0);
      expect(summary.buckets.length, 12);
      expect(summary.buckets[4].label, 'May');
      expect(summary.buckets[4].revenue, 500.0);
      expect(summary.buckets[11].label, 'Dec');
      expect(summary.buckets[11].revenue, 650.0); // 200 + 150 + 300 (excludes cancelled)
      expect(summary.topSellingItems.first.name, 'Butter Croissant');
      expect(
        summary.topSellingItems.any((i) => i.name == 'Legacy Drink'),
        isFalse,
      );
    });
  });
}
