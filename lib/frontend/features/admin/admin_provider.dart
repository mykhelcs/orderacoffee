import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/reports_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import '../auth/auth_provider.dart';
import '../menu/menu_provider.dart';
import '../orders/orders_provider.dart';

export '../orders/orders_provider.dart' show allOrdersStreamProvider;

final reportsRepositoryProvider = Provider<ReportsRepository>((ref) {
  return ReportsRepository();
});

final storeStatusProvider = StateProvider<bool>((ref) => true);

final allUsersStreamProvider = StreamProvider<List<UserProfile>>((ref) {
  return ref.watch(userRepositoryProvider).watchAllUsers();
});

final completedTodayProvider = FutureProvider<List<Order>>((ref) async {
  // Derive from allOrdersStreamProvider so completed/cancelled updates reflect immediately
  final allOrders = ref.watch(allOrdersStreamProvider).valueOrNull;
  final now = DateTime.now();
  final startOfDay = DateTime(now.year, now.month, now.day);
  if (allOrders != null) {
    return allOrders.where((o) {
      if (o.status != OrderStatus.completed) return false;
      final ts = o.updatedAt ?? o.createdAt ?? now;
      return !ts.isBefore(startOfDay);
    }).toList();
  }
  return ref.watch(orderRepositoryProvider).getCompletedToday(startOfDay);
});

final topSellingItemsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final completedToday = await ref.watch(completedTodayProvider.future);
  try {
    final now = DateTime.now();
    final startOfMonth = DateTime(now.year, now.month, 1);
    final items = await ref.watch(reportsRepositoryProvider).getTopItems(
          from: startOfMonth,
          to: now.add(const Duration(days: 1)),
        );
    if (items.isNotEmpty) return items;
  } catch (_) {
    // Fallback to aggregating from completedToday when offline/local
  }

  final countMap = <String, int>{};
  final nameMap = <String, String>{};
  final revenueMap = <String, double>{};

  for (final order in completedToday) {
    for (final item in order.items) {
      countMap[item.itemId] = (countMap[item.itemId] ?? 0) + item.qty;
      nameMap[item.itemId] = item.name;
      revenueMap[item.itemId] = (revenueMap[item.itemId] ?? 0.0) + item.total;
    }
  }

  final sortedKeys = countMap.keys.toList()
    ..sort((a, b) => (countMap[b] ?? 0).compareTo(countMap[a] ?? 0));

  return sortedKeys.map((itemId) {
    return {
      'itemId': itemId,
      'name': nameMap[itemId] ?? '',
      'qty': countMap[itemId] ?? 0,
      'revenue': revenueMap[itemId] ?? 0.0,
    };
  }).toList();
});

class AdminNotifier {
  AdminNotifier(this._ref);

  final Ref _ref;

  Future<void> advanceOrder(String orderId, OrderStatus next) async {
    await _ref.read(ordersProvider.notifier).advanceStatus(orderId, next);
    _ref.invalidate(completedTodayProvider);
    _ref.invalidate(topSellingItemsProvider);
  }

  Future<void> markOrderPaid(String orderId) async {
    final adminUid = _ref.read(authProvider).profile?.uid;
    await _ref
        .read(ordersProvider.notifier)
        .markPaymentPaid(orderId, handledBy: adminUid);
  }

  Future<CancelOrderResult> cancelOrder(
    String orderId, {
    String cancelReason = 'Cancelled by admin',
    bool simulateRefundFailure = false,
  }) async {
    final adminUid = _ref.read(authProvider).profile?.uid ?? 'admin';
    final result = await _ref.read(ordersProvider.notifier).cancelOrderWithReason(
          orderId,
          cancelReason: cancelReason,
          asStaff: true,
          cancelledBy: adminUid,
          cancelledByRole: 'admin',
          simulateRefundFailure: simulateRefundFailure,
        );
    _ref.invalidate(completedTodayProvider);
    _ref.invalidate(topSellingItemsProvider);
    return result;
  }

  Future<CancelOrderResult> retryRefund(String orderId) async {
    final result = await _ref.read(ordersProvider.notifier).retryRefund(orderId);
    _ref.invalidate(completedTodayProvider);
    _ref.invalidate(topSellingItemsProvider);
    return result;
  }

  Future<void> assignDriver(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    final repo = _ref.read(orderRepositoryProvider);
    String? prevDriverId;
    try {
      final before = await repo.getOrder(orderId);
      prevDriverId = before.driverId;
    } catch (_) {}

    await repo.assignDriver(
      orderId,
      driverId: driverId,
      driverName: driverName,
      driverPhone: driverPhone,
    );

    unawaited(() async {
      try {
        final after = await repo.getOrder(orderId);
        await _ref
            .read(notificationEventRepositoryProvider)
            .dispatchOrderEventNotifications(
              order: after,
              eventType: (prevDriverId != null &&
                      prevDriverId.isNotEmpty &&
                      prevDriverId != driverId)
                  ? NotificationEventType.driverReassigned
                  : NotificationEventType.driverAssigned,
              actorId: _ref.read(authProvider).profile?.uid,
              actorRole: _ref.read(authProvider).profile?.role ?? 'admin',
              previousDriverId: prevDriverId,
            );
      } catch (_) {}
    }());
  }

  Future<void> advanceRiderGps(Order order) async {
    final branch = (order.branchLat != null && order.branchLng != null)
        ? LatLng(order.branchLat!, order.branchLng!)
        : LocationService.defaultBranch.coordinates;
    final dest = (order.deliveryLat != null && order.deliveryLng != null)
        ? LatLng(order.deliveryLat!, order.deliveryLng!)
        : LocationService.defaultCustomerCoordinates;
    final current = (order.riderLat != null && order.riderLng != null)
        ? LatLng(order.riderLat!, order.riderLng!)
        : branch;

    final nextPos = LocationService.interpolateLocation(current, dest, 0.45);
    await _ref.read(orderRepositoryProvider).updateRiderLocation(
          order.id,
          nextPos.latitude,
          nextPos.longitude,
        );
  }

  Future<void> toggleItemAvailability(String itemId, bool isAvailable) async {
    await _ref.read(menuRepositoryProvider).toggleSoldOut(itemId, isAvailable);
  }

  Future<void> updateItemStock(String itemId, int newStock) async {
    await _ref.read(menuRepositoryProvider).updateStock(itemId, newStock);
  }

  Future<void> toggleItemHidden(String itemId, bool isHidden) async {
    await _ref.read(menuRepositoryProvider).toggleHidden(itemId, isHidden);
  }

  Future<String> createMenuItem(MenuItem item) async {
    return _ref.read(menuRepositoryProvider).createItem(item);
  }

  Future<void> updateMenuItem(MenuItem item) async {
    await _ref.read(menuRepositoryProvider).updateItem(item.id, item.toMap());
  }

  Future<void> deleteMenuItem(String itemId) async {
    await _ref.read(menuRepositoryProvider).deleteItem(itemId);
  }

  Future<void> updateUserRole(String uid, String newRole) async {
    await _ref.read(userRepositoryProvider).updateRole(uid, newRole);
    _ref.invalidate(allUsersStreamProvider);
  }

  void toggleStoreStatus(bool isOpen) {
    _ref.read(storeStatusProvider.notifier).state = isOpen;
  }
}

final adminProvider = Provider<AdminNotifier>((ref) {
  return AdminNotifier(ref);
});
