import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/delivery_eta_calculator.dart';

void main() {
  group('DeliveryEtaCalculator.estimateRouteFallback', () {
    test('applies 1.35x urban road winding factor and 22 km/h courier speed deterministically', () {
      const itPark = LatLng(10.3304, 123.9064);
      const fuente = LatLng(10.3103, 123.8936);

      final route = DeliveryEtaCalculator.estimateRouteFallback(itPark, fuente);

      expect(route.isRoadRoute, isFalse);
      expect(route.waypoints.length, 5);
      expect(route.waypoints.first, itPark);
      expect(route.waypoints.last, fuente);
      // Straight line IT Park -> Fuente is ~2.63 km -> *1.35 ≈ 3.55 km -> /22*60 ≈ 10 mins
      expect(route.distanceKm, greaterThan(3.0));
      expect(route.distanceKm, lessThan(4.5));
      expect(route.travelMinutes, greaterThanOrEqualTo(9));
      expect(route.travelMinutes, lessThanOrEqualTo(12));
    });

    test('returns 1 min minimum for very short doorstep distance without 10-min floor', () {
      const a = LatLng(10.3304, 123.9064);
      const b = LatLng(10.3308, 123.9066); // ~50 meters

      final route = DeliveryEtaCalculator.estimateRouteFallback(a, b);

      expect(route.distanceKm, lessThanOrEqualTo(0.15));
      expect(route.travelMinutes, 1);
    });

    test('does not artificially clamp long-distance routes at 45 minutes', () {
      const itPark = LatLng(10.3304, 123.9064);
      const carcar = LatLng(10.1066, 123.6402); // ~38 km away

      final route = DeliveryEtaCalculator.estimateRouteFallback(itPark, carcar);

      expect(route.distanceKm, greaterThan(40.0));
      expect(route.travelMinutes, greaterThan(45));
    });
  });

  group('DeliveryEtaCalculator.computePrepMinutes', () {
    test('scales deterministically with item count and active kitchen queue', () {
      final singleQuiet = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.received,
        itemCount: 1,
        activeQueueCount: 0,
      );
      final multiBusy = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.received,
        itemCount: 4,
        activeQueueCount: 3,
      );

      expect(singleQuiet, 5);
      // 5 base + (4-1)*2 = 6 + 3*2 = 6 => 17
      expect(multiBusy, 17);
    });

    test('caps item prep at +12 and queue load at +14', () {
      final extreme = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.received,
        itemCount: 25,
        activeQueueCount: 50,
      );

      // 5 + 12 + 14 = 31
      expect(extreme, 31);
    });

    test('reduces remaining prep during preparing, drops to handoff on ready, and 0 on outForDelivery', () {
      final received = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.received,
        itemCount: 3,
        activeQueueCount: 2,
      );
      final preparing = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.preparing,
        itemCount: 3,
        activeQueueCount: 2,
      );
      final readyDelivery = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.ready,
        itemCount: 3,
        activeQueueCount: 2,
      );
      final readyPickup = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.pickup,
        status: OrderStatus.ready,
        itemCount: 3,
        activeQueueCount: 2,
      );
      final outForDelivery = DeliveryEtaCalculator.computePrepMinutes(
        type: OrderType.delivery,
        status: OrderStatus.outForDelivery,
        itemCount: 3,
        activeQueueCount: 2,
      );

      expect(preparing, lessThan(received));
      expect(preparing, greaterThanOrEqualTo(2));
      expect(readyDelivery, 2);
      expect(readyPickup, 0);
      expect(outForDelivery, 0);
    });
  });

  group('DeliveryEtaCalculator.computeEstimate', () {
    final fixedNow = DateTime(2026, 12, 4, 22, 0);

    test('computes deterministic range, arrival time, and headline for delivery order', () {
      const route = RouteMetrics(
        distanceKm: 2.8,
        travelMinutes: 9,
        waypoints: [LatLng(10.3304, 123.9064), LatLng(10.3103, 123.8936)],
        isRoadRoute: true,
      );

      final est = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.delivery,
        status: OrderStatus.received,
        itemCount: 2,
        activeQueueCount: 1,
        route: route,
        now: fixedNow,
      );

      // prep = 5 + 2 + 2 = 9, travel = 9, total = 18 -> range 18–23 mins
      expect(est.prepMinutes, 9);
      expect(est.travelMinutes, 9);
      expect(est.totalMinutes, 18);
      expect(est.minMinutes, 18);
      expect(est.maxMinutes, 23);
      expect(est.headline, '18–23 mins');
      expect(est.estimatedArrivalAt, DateTime(2026, 12, 4, 22, 18));
      expect(est.isRoadRoute, isTrue);
    });

    test('uses travel-only time once outForDelivery and shows Arriving now within 150m', () {
      const farRoute = RouteMetrics(
        distanceKm: 2.0,
        travelMinutes: 6,
        waypoints: [LatLng(10.32, 123.90), LatLng(10.31, 123.89)],
        isRoadRoute: true,
      );
      final enRoute = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.delivery,
        status: OrderStatus.outForDelivery,
        itemCount: 5,
        activeQueueCount: 4,
        route: farRoute,
        now: fixedNow,
      );
      expect(enRoute.prepMinutes, 0);
      expect(enRoute.travelMinutes, 6);
      expect(enRoute.totalMinutes, 6);
      expect(enRoute.headline, '6–10 mins');

      const doorstepRoute = RouteMetrics(
        distanceKm: 0.12,
        travelMinutes: 1,
        waypoints: [LatLng(10.3104, 123.8937), LatLng(10.3103, 123.8936)],
        isRoadRoute: true,
      );
      final arriving = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.delivery,
        status: OrderStatus.outForDelivery,
        itemCount: 5,
        activeQueueCount: 4,
        route: doorstepRoute,
        now: fixedNow,
      );
      expect(arriving.headline, 'Arriving now');
      expect(arriving.totalMinutes, 1);
    });

    test('handles terminal and pickup/dine-in states cleanly', () {
      final delivered = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.delivery,
        status: OrderStatus.completed,
        itemCount: 1,
        activeQueueCount: 0,
        now: fixedNow,
      );
      expect(delivered.headline, 'Delivered');
      expect(delivered.totalMinutes, 0);

      final cancelled = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.delivery,
        status: OrderStatus.cancelled,
        itemCount: 1,
        activeQueueCount: 0,
        now: fixedNow,
      );
      expect(cancelled.headline, 'Cancelled');
      expect(cancelled.totalMinutes, 0);

      final pickupReady = DeliveryEtaCalculator.computeEstimate(
        type: OrderType.pickup,
        status: OrderStatus.ready,
        itemCount: 2,
        activeQueueCount: 3,
        now: fixedNow,
      );
      expect(pickupReady.headline, 'Ready now');
      expect(pickupReady.travelMinutes, 0);
    });

    test('countActiveBranchQueue counts received/preparing orders for same branch excluding self', () {
      const orders = [
        Order(
          id: 'o1',
          userId: 'u1',
          userName: 'A',
          items: [],
          total: 100,
          type: OrderType.delivery,
          payment: PaymentMethod.cash,
          status: OrderStatus.preparing,
          branchId: 'branch-itpark',
        ),
        Order(
          id: 'o2',
          userId: 'u2',
          userName: 'B',
          items: [],
          total: 100,
          type: OrderType.pickup,
          payment: PaymentMethod.gcash,
          status: OrderStatus.received,
          branchId: 'branch-itpark',
        ),
        Order(
          id: 'o3',
          userId: 'u3',
          userName: 'C',
          items: [],
          total: 100,
          type: OrderType.delivery,
          payment: PaymentMethod.cash,
          status: OrderStatus.outForDelivery,
          branchId: 'branch-itpark',
        ),
        Order(
          id: 'o4',
          userId: 'u4',
          userName: 'D',
          items: [],
          total: 100,
          type: OrderType.delivery,
          payment: PaymentMethod.cash,
          status: OrderStatus.preparing,
          branchId: 'branch-srp',
        ),
      ];

      expect(
        DeliveryEtaCalculator.countActiveBranchQueue(
          orders,
          branchId: 'branch-itpark',
          excludeOrderId: 'o1',
        ),
        1,
      );
      expect(
        DeliveryEtaCalculator.countActiveBranchQueue(
          orders,
          branchId: 'branch-itpark',
        ),
        2,
      );
    });
  });
}
