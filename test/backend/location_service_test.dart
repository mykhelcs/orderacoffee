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
}
