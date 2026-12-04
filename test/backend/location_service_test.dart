import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/services/location_service.dart';

void main() {
  group('LocationService.detectCurrentLocation', () {
    test('returns serviceDisabled when device GPS is turned off', () async {
      final service = LocationService(
        isLocationServiceEnabledFn: () async => false,
      );

      final outcome = await service.detectCurrentLocation();

      expect(outcome.status, GpsLocationStatus.serviceDisabled);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.coordinates, isNull);
    });

    test('returns permissionDenied when customer denies runtime permission', () async {
      final service = LocationService(
        isLocationServiceEnabledFn: () async => true,
        checkPermissionFn: () async => LocationPermission.denied,
        requestPermissionFn: () async => LocationPermission.denied,
      );

      final outcome = await service.detectCurrentLocation();

      expect(outcome.status, GpsLocationStatus.permissionDenied);
      expect(outcome.isSuccess, isFalse);
    });

    test('returns permissionDeniedForever when permission is permanently denied', () async {
      final service = LocationService(
        isLocationServiceEnabledFn: () async => true,
        checkPermissionFn: () async => LocationPermission.deniedForever,
      );

      final outcome = await service.detectCurrentLocation();

      expect(outcome.status, GpsLocationStatus.permissionDeniedForever);
      expect(outcome.isSuccess, isFalse);
    });

    test('returns success with coordinates when GPS and permission are granted', () async {
      final service = LocationService(
        isLocationServiceEnabledFn: () async => true,
        checkPermissionFn: () async => LocationPermission.whileInUse,
        getCurrentPositionFn: () async => const LatLng(10.3311, 123.9077),
      );

      final outcome = await service.detectCurrentLocation();

      expect(outcome.status, GpsLocationStatus.success);
      expect(outcome.isSuccess, isTrue);
      expect(outcome.coordinates, const LatLng(10.3311, 123.9077));
    });

    test('reverseGeocode parses OpenStreetMap Nominatim display_name freely', () async {
      final client = MockClient((request) async {
        expect(request.url.host, 'nominatim.openstreetmap.org');
        return http.Response(
          '{"display_name":"V. Padriga St, Apas, Cebu City, Central Visayas"}',
          200,
        );
      });
      final service = LocationService(httpClient: client);

      final addr = await service.reverseGeocode(const LatLng(10.3304, 123.9064));
      expect(addr, 'V. Padriga St, Apas, Cebu City, Central Visayas');
    });
  });

  group('LocationService.fetchRoadRoute (OSRM)', () {
    setUp(() {
      LocationService.clearRouteCacheForTest();
    });

    test('parses OSRM road distance, traffic-adjusted duration, and polyline and caches result', () async {
      var requestCount = 0;
      final client = MockClient((request) async {
        requestCount++;
        expect(request.url.host, 'router.project-osrm.org');
        expect(request.url.path, contains('/route/v1/driving/'));
        return http.Response(
          '{"code":"Ok","routes":[{"distance":3250.0,"duration":540.0,"geometry":{"type":"LineString","coordinates":[[123.9064,10.3304],[123.9010,10.3200],[123.8936,10.3103]]}}]}',
          200,
        );
      });
      final service = LocationService(httpClient: client);
      const from = LatLng(10.3304, 123.9064);
      const to = LatLng(10.3103, 123.8936);

      final first = await service.fetchRoadRoute(from, to);
      final second = await service.fetchRoadRoute(from, to);

      expect(requestCount, 1);
      expect(first.isRoadRoute, isTrue);
      expect(first.distanceKm, 3.25);
      // 540s = 9 min * 1.15 urban scooter factor = 10.35 -> ceil = 11 mins
      expect(first.travelMinutes, 11);
      expect(first.waypoints.length, 3);
      expect(first.waypoints.first, const LatLng(10.3304, 123.9064));
      expect(first.waypoints.last, const LatLng(10.3103, 123.8936));
      expect(second.distanceKm, first.distanceKm);
      expect(second.travelMinutes, first.travelMinutes);
    });

    test('falls back deterministically when OSRM fails with HTTP 500', () async {
      final client = MockClient((_) async => http.Response('Service Unavailable', 500));
      final service = LocationService(httpClient: client);

      final route = await service.fetchRoadRoute(
        const LatLng(10.3304, 123.9064),
        const LatLng(10.3103, 123.8936),
      );

      expect(route.isRoadRoute, isFalse);
      expect(route.distanceKm, greaterThan(3.0));
      expect(route.travelMinutes, greaterThanOrEqualTo(9));
      expect(route.waypoints.length, 5);
    });
  });
}
