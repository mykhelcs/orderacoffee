import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'package:geolocator/geolocator.dart';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'delivery_eta_calculator.dart';

/// Outcome status when detecting device GPS location.
enum GpsLocationStatus {
  success,
  serviceDisabled,
  permissionDenied,
  permissionDeniedForever,
  error,
}

/// Structured result of attempting to acquire the customer's GPS coordinates.
class GpsLocationOutcome {
  const GpsLocationOutcome({
    required this.status,
    this.coordinates,
    this.errorMessage,
  });

  final GpsLocationStatus status;
  final LatLng? coordinates;
  final String? errorMessage;

  bool get isSuccess =>
      status == GpsLocationStatus.success && coordinates != null;
}

/// Represents a physical CafeGO coffee shop branch with GPS coordinates.
class CafeBranch {
  const CafeBranch({
    required this.id,
    required this.name,
    required this.address,
    required this.city,
    required this.hours,
    required this.lat,
    required this.lng,
    this.phone = '+63 32 888 2233',
  });

  final String id;
  final String name;
  final String address;
  final String city;
  final String hours;
  final double lat;
  final double lng;
  final String phone;

  LatLng get coordinates => LatLng(lat, lng);
}

/// Official CafeGO Cebu City flagship branches.
const List<CafeBranch> kCafeBranches = [
  CafeBranch(
    id: 'branch-itpark',
    name: 'CafeGO Cebu IT Park',
    address: 'V. Padriga St, Cebu IT Park, Lahug, Cebu City',
    city: 'Cebu City',
    hours: '6:30 AM – 11:00 PM Daily',
    lat: 10.3304,
    lng: 123.9064,
  ),
  CafeBranch(
    id: 'branch-ayala-cebu',
    name: 'CafeGO Ayala Center Cebu',
    address: 'Cebu Business Park, Archbishop Reyes Ave, Cebu City',
    city: 'Cebu City',
    hours: '6:00 AM – 10:30 PM Daily',
    lat: 10.3173,
    lng: 123.9058,
  ),
  CafeBranch(
    id: 'branch-fuente',
    name: 'CafeGO Fuente Osmeña',
    address: 'Fuente Osmeña Circle, Capitol Site, Cebu City',
    city: 'Cebu City',
    hours: '7:00 AM – 11:00 PM Daily',
    lat: 10.3103,
    lng: 123.8936,
  ),
  CafeBranch(
    id: 'branch-srp',
    name: 'CafeGO SM Seaside Cebu',
    address: 'South Road Properties (SRP), Cebu City',
    city: 'Cebu City',
    hours: '6:30 AM – 10:00 PM Daily',
    lat: 10.2818,
    lng: 123.8805,
  ),
];

/// Geolocation, distance, ETA, and route interpolation service for CafeGO.
class LocationService {
  const LocationService({
    http.Client? httpClient,
    Future<bool> Function()? isLocationServiceEnabledFn,
    Future<LocationPermission> Function()? checkPermissionFn,
    Future<LocationPermission> Function()? requestPermissionFn,
    Future<LatLng> Function()? getCurrentPositionFn,
    Stream<LatLng> Function()? positionStreamOverride,
  })  : _httpClient = httpClient,
        _isLocationServiceEnabledFn = isLocationServiceEnabledFn,
        _checkPermissionFn = checkPermissionFn,
        _requestPermissionFn = requestPermissionFn,
        _getCurrentPositionFn = getCurrentPositionFn,
        _positionStreamOverride = positionStreamOverride;

  final http.Client? _httpClient;
  final Future<bool> Function()? _isLocationServiceEnabledFn;
  final Future<LocationPermission> Function()? _checkPermissionFn;
  final Future<LocationPermission> Function()? _requestPermissionFn;
  final Future<LatLng> Function()? _getCurrentPositionFn;
  final Stream<LatLng> Function()? _positionStreamOverride;

  /// Default Cebu City fallback coordinates (Cebu Business Park / IT Park corridor).
  static const LatLng defaultCustomerCoordinates = LatLng(10.3235, 123.9050);

  /// Default CafeGO flagship branch.
  static CafeBranch get defaultBranch => kCafeBranches.first;

  /// Finds a [CafeBranch] by ID or name substring, falling back to [defaultBranch].
  static CafeBranch findBranch(String query) {
    final lower = query.toLowerCase();
    return kCafeBranches.firstWhere(
      (b) =>
          b.id.toLowerCase() == lower ||
          b.id.toLowerCase().contains(lower) ||
          b.name.toLowerCase().contains(lower),
      orElse: () => defaultBranch,
    );
  }

  /// Alias for [interpolateAlongRoute].
  static LatLng interpolateLocation(
    LatLng start,
    LatLng end,
    double progress,
  ) =>
      interpolateAlongRoute(start, end, progress);

  static const Duration _routeCacheTtl = Duration(minutes: 5);
  static const int _maxRouteCacheEntries = 64;
  static final Map<String, ({RouteMetrics metrics, DateTime fetchedAt})>
      _routeCache = {};

  @visibleForTesting
  static void clearRouteCacheForTest() => _routeCache.clear();

  static String _routeCacheKey(LatLng from, LatLng to) =>
      '${from.latitude.toStringAsFixed(4)},${from.longitude.toStringAsFixed(4)}'
      '->${to.latitude.toStringAsFixed(4)},${to.longitude.toStringAsFixed(4)}';

  /// Computes great-circle distance in kilometers between two coordinates.
  static double computeDistanceKm(LatLng from, LatLng to) =>
      DeliveryEtaCalculator.computeStraightLineKm(from, to);

  /// Computes distance-based delivery fee in PHP for a pre-calculated [distanceKm].
  /// Base fee is ₱45 for up to 2.0 km, with ₱10 per extra km (rounded to nearest ₱5).
  static double computeDeliveryFeeForKm(double distanceKm) {
    if (distanceKm <= 2.0) return 45.0;
    final extra = ((distanceKm - 2.0) * 10.0 / 5.0).round() * 5.0;
    return 45.0 + extra;
  }

  /// Computes distance-based delivery fee in PHP.
  /// Base fee is ₱45 for up to 2.0 km, with ₱10 per extra km (rounded to nearest ₱5).
  static double computeDeliveryFeeByDistance(LatLng branch, LatLng customer) {
    final km = computeDistanceKm(branch, customer);
    return computeDeliveryFeeForKm(km);
  }

  /// Estimates delivery time in minutes based on distance (prep + rider travel).
  /// Delegates to [DeliveryEtaCalculator] without artificial 10..45 min clamps.
  static int computeEtaMinutes(
    LatLng branch,
    LatLng destination, {
    bool includePrepTime = true,
    int itemCount = 1,
    int activeQueueCount = 0,
  }) {
    final fallbackRoute =
        DeliveryEtaCalculator.estimateRouteFallback(branch, destination);
    if (!includePrepTime) return fallbackRoute.travelMinutes;
    final prep = DeliveryEtaCalculator.computePrepMinutes(
      type: OrderType.delivery,
      status: OrderStatus.received,
      itemCount: itemCount,
      activeQueueCount: activeQueueCount,
    );
    return prep + fallbackRoute.travelMinutes;
  }

  /// Fetches real driving road distance, traffic-adjusted duration, and street
  /// geometry via free OpenStreetMap OSRM routing, with an in-memory cache and
  /// deterministic Haversine fallback when offline or in tests.
  Future<RouteMetrics> fetchRoadRoute(LatLng from, LatLng to) async {
    final cacheKey = _routeCacheKey(from, to);
    final cached = _routeCache[cacheKey];
    if (cached != null &&
        DateTime.now().difference(cached.fetchedAt) < _routeCacheTtl) {
      return cached.metrics;
    }

    if (_isTestBinding && _httpClient == null) {
      return DeliveryEtaCalculator.estimateRouteFallback(from, to);
    }

    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final path =
          '/route/v1/driving/${from.longitude.toStringAsFixed(6)},${from.latitude.toStringAsFixed(6)};'
          '${to.longitude.toStringAsFixed(6)},${to.latitude.toStringAsFixed(6)}';
      final uri = Uri.https(
        'router.project-osrm.org',
        path,
        const {
          'overview': 'simplified',
          'geometries': 'geojson',
        },
      );
      final resp = await client.get(
        uri,
        headers: const {'User-Agent': 'CafeGO-OrderApp/1.0'},
      ).timeout(const Duration(seconds: 4));

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic> && decoded['code'] == 'Ok') {
          final routes = decoded['routes'];
          if (routes is List && routes.isNotEmpty) {
            final primary = routes.first as Map<String, dynamic>;
            final distanceMeters = (primary['distance'] as num?)?.toDouble();
            final durationSeconds = (primary['duration'] as num?)?.toDouble();
            if (distanceMeters != null && durationSeconds != null) {
              final roadKm = double.parse(
                (distanceMeters / 1000.0).toStringAsFixed(2),
              );
              final travelMins = math.max(
                1,
                ((durationSeconds / 60.0) *
                        DeliveryEtaCalculator.osrmTrafficMultiplier)
                    .ceil(),
              );
              final waypoints = <LatLng>[];
              final geometry = primary['geometry'];
              if (geometry is Map<String, dynamic> &&
                  geometry['coordinates'] is List) {
                for (final pair in geometry['coordinates'] as List) {
                  if (pair is List && pair.length >= 2) {
                    final lng = (pair[0] as num?)?.toDouble();
                    final lat = (pair[1] as num?)?.toDouble();
                    if (lat != null && lng != null) {
                      waypoints.add(LatLng(lat, lng));
                    }
                  }
                }
              }

              final metrics = RouteMetrics(
                distanceKm: roadKm,
                travelMinutes: travelMins,
                waypoints: waypoints.length >= 2
                    ? waypoints
                    : DeliveryEtaCalculator.generateFallbackWaypoints(from, to),
                isRoadRoute: true,
              );

              if (_routeCache.length >= _maxRouteCacheEntries) {
                _routeCache.remove(_routeCache.keys.first);
              }
              _routeCache[cacheKey] = (
                metrics: metrics,
                fetchedAt: DateTime.now(),
              );
              return metrics;
            }
          }
        }
      }
    } catch (_) {
    } finally {
      if (ownsClient) client.close();
    }

    return DeliveryEtaCalculator.estimateRouteFallback(from, to);
  }

  /// Finds the nearest [CafeBranch] to [target].
  static CafeBranch findNearestBranch(LatLng target) {
    CafeBranch nearest = kCafeBranches.first;
    double minKm = computeDistanceKm(nearest.coordinates, target);
    for (final b in kCafeBranches.skip(1)) {
      final km = computeDistanceKm(b.coordinates, target);
      if (km < minKm) {
        minKm = km;
        nearest = b;
      }
    }
    return nearest;
  }

  /// Generates realistic street-grid route waypoints between [start] and [end].
  static List<LatLng> generateRouteWaypoints(LatLng start, LatLng end) =>
      DeliveryEtaCalculator.generateFallbackWaypoints(start, end);

  /// Interpolates a position along the route waypoints for [progress] in `0.0..1.0`.
  static LatLng interpolateAlongRoute(
    LatLng start,
    LatLng end,
    double progress,
  ) {
    final t = progress.clamp(0.0, 1.0);
    final waypoints = generateRouteWaypoints(start, end);
    if (t <= 0.0) return waypoints.first;
    if (t >= 1.0) return waypoints.last;

    final segments = waypoints.length - 1;
    final scaled = t * segments;
    final idx = math.min(scaled.floor(), segments - 1);
    final localT = scaled - idx;

    final p0 = waypoints[idx];
    final p1 = waypoints[idx + 1];
    return LatLng(
      p0.latitude + (p1.latitude - p0.latitude) * localT,
      p0.longitude + (p1.longitude - p0.longitude) * localT,
    );
  }

  static bool get _isTestBinding {
    try {
      final name = WidgetsBinding.instance.runtimeType.toString();
      return name.contains('TestWidgetsFlutterBinding') ||
          name.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return false;
    }
  }

  /// Attempts to acquire the user's current GPS coordinates via [Geolocator],
  /// returning explicit service/permission failure statuses for UI prompting.
  Future<GpsLocationOutcome> detectCurrentLocation() async {
    if (_isTestBinding &&
        _isLocationServiceEnabledFn == null &&
        _checkPermissionFn == null &&
        _requestPermissionFn == null &&
        _getCurrentPositionFn == null) {
      return const GpsLocationOutcome(
        status: GpsLocationStatus.error,
        errorMessage: 'Geolocator bypassed in test binding',
      );
    }
    try {
      final serviceEnabled = await (_isLocationServiceEnabledFn?.call() ??
          Geolocator.isLocationServiceEnabled());
      if (!serviceEnabled) {
        return const GpsLocationOutcome(
          status: GpsLocationStatus.serviceDisabled,
        );
      }

      LocationPermission permission = await (_checkPermissionFn?.call() ??
          Geolocator.checkPermission());
      if (permission == LocationPermission.denied) {
        permission = await (_requestPermissionFn?.call() ??
            Geolocator.requestPermission());
        if (permission == LocationPermission.denied) {
          return const GpsLocationOutcome(
            status: GpsLocationStatus.permissionDenied,
          );
        }
      }

      if (permission == LocationPermission.deniedForever) {
        return const GpsLocationOutcome(
          status: GpsLocationStatus.permissionDeniedForever,
        );
      }

      if (_getCurrentPositionFn != null) {
        final coords = await _getCurrentPositionFn();
        return GpsLocationOutcome(
          status: GpsLocationStatus.success,
          coordinates: coords,
        );
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 6),
        ),
      );
      return GpsLocationOutcome(
        status: GpsLocationStatus.success,
        coordinates: LatLng(pos.latitude, pos.longitude),
      );
    } catch (e) {
      return GpsLocationOutcome(
        status: GpsLocationStatus.error,
        errorMessage: e.toString(),
      );
    }
  }

  /// Opens the device location settings screen.
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();

  /// Opens the application settings screen so the user can grant permissions.
  Future<bool> openAppSettings() => Geolocator.openAppSettings();

  /// Free reverse-geocoding via OpenStreetMap Nominatim (returns null on failure).
  Future<String?> reverseGeocode(LatLng coords) async {
    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final uri = Uri.https(
        'nominatim.openstreetmap.org',
        '/reverse',
        {
          'format': 'jsonv2',
          'lat': coords.latitude.toStringAsFixed(6),
          'lon': coords.longitude.toStringAsFixed(6),
        },
      );
      final resp = await client.get(
        uri,
        headers: const {'User-Agent': 'CafeGO-OrderApp/1.0'},
      ).timeout(const Duration(seconds: 5));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
        final display = (decoded['display_name'] as String? ?? '').trim();
        if (display.isNotEmpty) return display;
      }
    } catch (_) {
    } finally {
      if (ownsClient) client.close();
    }
    return null;
  }

  /// Free forward-geocoding via OpenStreetMap Nominatim (returns null on failure).
  Future<LatLng?> geocodeAddress(String address) async {
    final clean = address.trim();
    if (clean.isEmpty) return null;
    if (_isTestBinding && _httpClient == null) return null;
    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final uri = Uri.https(
        'nominatim.openstreetmap.org',
        '/search',
        {
          'format': 'jsonv2',
          'limit': '1',
          'q': clean,
        },
      );
      final resp = await client.get(
        uri,
        headers: const {'User-Agent': 'CafeGO-OrderApp/1.0'},
      ).timeout(const Duration(seconds: 5));
      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final decoded = jsonDecode(resp.body);
        if (decoded is List && decoded.isNotEmpty) {
          final first = decoded.first as Map<String, dynamic>;
          final lat = double.tryParse('${first['lat'] ?? ''}');
          final lon = double.tryParse('${first['lon'] ?? ''}');
          if (lat != null && lon != null) {
            return LatLng(lat, lon);
          }
        }
      }
    } catch (_) {
    } finally {
      if (ownsClient) client.close();
    }
    return null;
  }

  /// Streams continuous driver GPS positions when sharing live delivery location.
  Stream<LatLng> watchPositionStream({int distanceFilterMeters = 20}) {
    if (_positionStreamOverride != null) {
      return _positionStreamOverride();
    }
    if (_isTestBinding) {
      return const Stream.empty();
    }
    return Geolocator.getPositionStream(
      locationSettings: LocationSettings(
        accuracy: LocationAccuracy.high,
        distanceFilter: distanceFilterMeters,
      ),
    ).map((pos) => LatLng(pos.latitude, pos.longitude));
  }

  /// Attempts to acquire the user's current GPS coordinates via [Geolocator].
  /// Falls back gracefully to [defaultCustomerCoordinates] if permissions or services are unavailable.
  Future<LatLng> getCurrentLocation() async {
    final outcome = await detectCurrentLocation();
    return outcome.coordinates ?? defaultCustomerCoordinates;
  }
}
