import 'dart:math' as math;
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/order.dart';

/// Pure road or fallback route telemetry between two GPS points.
class RouteMetrics {
  const RouteMetrics({
    required this.distanceKm,
    required this.travelMinutes,
    required this.waypoints,
    required this.isRoadRoute,
  });

  final double distanceKm;
  final int travelMinutes;
  final List<LatLng> waypoints;
  final bool isRoadRoute;
}

/// Deterministic, status-aware delivery or preparation ETA estimate.
class DeliveryEtaEstimate {
  const DeliveryEtaEstimate({
    required this.distanceKm,
    required this.prepMinutes,
    required this.travelMinutes,
    required this.totalMinutes,
    required this.minMinutes,
    required this.maxMinutes,
    required this.estimatedArrivalAt,
    required this.isRoadRoute,
    required this.headline,
  });

  final double distanceKm;
  final int prepMinutes;
  final int travelMinutes;
  final int totalMinutes;
  final int minMinutes;
  final int maxMinutes;
  final DateTime estimatedArrivalAt;
  final bool isRoadRoute;
  final String headline;

  String get rangeLabel => '$minMinutes–$maxMinutes mins';
}

/// Pure, zero-I/O deterministic calculator for CafeGO route fallback,
/// kitchen preparation time, and live status-aware delivery ETA.
class DeliveryEtaCalculator {
  DeliveryEtaCalculator._();

  static const Distance _distance = Distance();

  /// Urban road-winding multiplier applied to straight-line Haversine distance
  /// when live OSRM road routing is unavailable.
  static const double urbanRoadFactor = 1.35;

  /// Realistic average urban motorcycle courier speed in Cebu (km/h).
  static const double averageCourierSpeedKmh = 22.0;

  /// Multiplier applied to raw OSRM driving duration to account for urban
  /// traffic stops, parking, and building handoff.
  static const double osrmTrafficMultiplier = 1.15;

  /// Doorstep proximity threshold (km) for "Arriving now".
  static const double arrivingNowThresholdKm = 0.15;

  /// Base kitchen prep time (minutes) for a single-item order with empty queue.
  static const int basePrepMinutes = 5;

  /// Additional prep minutes per extra item beyond the first.
  static const int perExtraItemPrepMinutes = 2;

  /// Maximum additional prep minutes contributed by item count.
  static const int maxItemPrepBonusMinutes = 12;

  /// Additional prep minutes per active order ahead in the same branch queue.
  static const int perQueueOrderMinutes = 2;

  /// Maximum additional prep minutes contributed by kitchen queue load.
  static const int maxQueueLoadMinutes = 14;

  /// Rider pickup handoff buffer when a delivery order is already marked Ready.
  static const int readyDeliveryHandoffMinutes = 2;

  /// Computes great-circle straight-line distance in kilometers.
  static double computeStraightLineKm(LatLng from, LatLng to) {
    final meters = _distance.as(LengthUnit.Meter, from, to);
    return double.parse((meters / 1000.0).toStringAsFixed(2));
  }

  /// Generates deterministic 5-point urban-grid fallback waypoints.
  static List<LatLng> generateFallbackWaypoints(LatLng start, LatLng end) {
    final dLat = end.latitude - start.latitude;
    final dLng = end.longitude - start.longitude;
    return [
      start,
      LatLng(start.latitude + dLat * 0.28, start.longitude + dLng * 0.12),
      LatLng(start.latitude + dLat * 0.52, start.longitude + dLng * 0.48),
      LatLng(start.latitude + dLat * 0.78, start.longitude + dLng * 0.84),
      end,
    ];
  }

  /// Deterministic offline/fallback route estimation using Haversine × 1.35
  /// road factor and 22 km/h urban motorcycle speed (no artificial 45-min cap).
  static RouteMetrics estimateRouteFallback(LatLng from, LatLng to) {
    final straightKm = computeStraightLineKm(from, to);
    final roadKm =
        double.parse((straightKm * urbanRoadFactor).toStringAsFixed(2));
    final travelMinutes = roadKm <= arrivingNowThresholdKm
        ? 1
        : math.max(1, (roadKm / averageCourierSpeedKmh * 60.0).ceil());

    return RouteMetrics(
      distanceKm: roadKm,
      travelMinutes: travelMinutes,
      waypoints: generateFallbackWaypoints(from, to),
      isRoadRoute: false,
    );
  }

  /// Counts active orders (`received` or `preparing`) at [branchId] excluding
  /// [excludeOrderId] so kitchen queue load scales deterministically.
  static int countActiveBranchQueue(
    List<Order> allOrders, {
    String? branchId,
    String? excludeOrderId,
  }) {
    final normalizedBranch = (branchId ?? '').trim().toLowerCase();
    return allOrders.where((o) {
      if (excludeOrderId != null && o.id == excludeOrderId) return false;
      if (o.status != OrderStatus.received &&
          o.status != OrderStatus.preparing) {
        return false;
      }
      if (normalizedBranch.isEmpty) return true;
      final orderBranch = (o.branchId ?? '').trim().toLowerCase();
      return orderBranch.isEmpty || orderBranch == normalizedBranch;
    }).length;
  }

  /// Computes deterministic remaining kitchen preparation time in minutes.
  static int computePrepMinutes({
    required OrderType type,
    required OrderStatus status,
    required int itemCount,
    required int activeQueueCount,
  }) {
    switch (status) {
      case OrderStatus.completed:
      case OrderStatus.cancelled:
      case OrderStatus.outForDelivery:
        return 0;
      case OrderStatus.ready:
        return type == OrderType.delivery ? readyDeliveryHandoffMinutes : 0;
      case OrderStatus.received:
      case OrderStatus.preparing:
        final safeItems = itemCount < 1 ? 1 : itemCount;
        final safeQueue = activeQueueCount < 0 ? 0 : activeQueueCount;
        final extraItemMins = math.min(
          maxItemPrepBonusMinutes,
          (safeItems - 1) * perExtraItemPrepMinutes,
        );
        final queueMins = math.min(
          maxQueueLoadMinutes,
          safeQueue * perQueueOrderMinutes,
        );
        final fullPrep = basePrepMinutes + extraItemMins + queueMins;
        if (status == OrderStatus.preparing) {
          return math.max(2, (fullPrep * 0.6).ceil());
        }
        return fullPrep;
    }
  }

  /// Computes a complete, deterministic [DeliveryEtaEstimate] given an explicit
  /// [now] clock timestamp.
  static DeliveryEtaEstimate computeEstimate({
    required OrderType type,
    required OrderStatus status,
    required int itemCount,
    required int activeQueueCount,
    RouteMetrics? route,
    required DateTime now,
  }) {
    final isRoad = route?.isRoadRoute ?? false;
    final distanceKm =
        type == OrderType.delivery ? (route?.distanceKm ?? 0.0) : 0.0;

    if (status == OrderStatus.completed) {
      return DeliveryEtaEstimate(
        distanceKm: distanceKm,
        prepMinutes: 0,
        travelMinutes: 0,
        totalMinutes: 0,
        minMinutes: 0,
        maxMinutes: 0,
        estimatedArrivalAt: now,
        isRoadRoute: isRoad,
        headline: type == OrderType.delivery ? 'Delivered' : 'Completed',
      );
    }

    if (status == OrderStatus.cancelled) {
      return DeliveryEtaEstimate(
        distanceKm: distanceKm,
        prepMinutes: 0,
        travelMinutes: 0,
        totalMinutes: 0,
        minMinutes: 0,
        maxMinutes: 0,
        estimatedArrivalAt: now,
        isRoadRoute: isRoad,
        headline: 'Cancelled',
      );
    }

    final prepMinutes = computePrepMinutes(
      type: type,
      status: status,
      itemCount: itemCount,
      activeQueueCount: activeQueueCount,
    );

    final travelMinutes =
        type == OrderType.delivery ? (route?.travelMinutes ?? 0) : 0;
    final totalMinutes = prepMinutes + travelMinutes;

    if (type != OrderType.delivery && status == OrderStatus.ready) {
      return DeliveryEtaEstimate(
        distanceKm: 0.0,
        prepMinutes: 0,
        travelMinutes: 0,
        totalMinutes: 0,
        minMinutes: 0,
        maxMinutes: 0,
        estimatedArrivalAt: now,
        isRoadRoute: false,
        headline: 'Ready now',
      );
    }

    if (type == OrderType.delivery &&
        status == OrderStatus.outForDelivery &&
        route != null &&
        distanceKm <= arrivingNowThresholdKm) {
      return DeliveryEtaEstimate(
        distanceKm: distanceKm,
        prepMinutes: 0,
        travelMinutes: 1,
        totalMinutes: 1,
        minMinutes: 1,
        maxMinutes: 2,
        estimatedArrivalAt: now.add(const Duration(minutes: 1)),
        isRoadRoute: isRoad,
        headline: 'Arriving now',
      );
    }

    final minMinutes = totalMinutes <= 2 ? 1 : totalMinutes;
    final spread = totalMinutes <= 15 ? 4 : 5;
    final maxMinutes = totalMinutes <= 2 ? 3 : totalMinutes + spread;

    return DeliveryEtaEstimate(
      distanceKm: distanceKm,
      prepMinutes: prepMinutes,
      travelMinutes: travelMinutes,
      totalMinutes: totalMinutes,
      minMinutes: minMinutes,
      maxMinutes: maxMinutes,
      estimatedArrivalAt: now.add(Duration(minutes: totalMinutes)),
      isRoadRoute: isRoad,
      headline: '$minMinutes–$maxMinutes mins',
    );
  }
}
