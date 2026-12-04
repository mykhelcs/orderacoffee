import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import '../auth/auth_provider.dart';
import '../orders/orders_provider.dart';

/// Coordinates driver-specific delivery mutations without coupling to AdminNotifier.
class DriverNotifier {
  DriverNotifier(this._ref);

  final Ref _ref;

  /// Confirms order pickup on the single-driver dashboard and triggers Out for Delivery.
  Future<void> markOutForDelivery(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    await _ref.read(orderRepositoryProvider).driverMarkOutForDelivery(
          orderId,
          driverId: driverId,
          driverName: driverName,
          driverPhone: driverPhone,
        );
    await _ref.read(userRepositoryProvider).recordDriverDeliveryStart(
          driverId,
          orderId,
        );
    try {
      final order = await _ref.read(orderRepositoryProvider).getOrder(orderId);
      await _ref
          .read(notificationEventRepositoryProvider)
          .dispatchOrderEventNotifications(
            order: order,
            eventType: NotificationEventType.outForDelivery,
            actorId: driverId,
            actorRole: 'driver',
          );
    } catch (_) {}
  }

  Future<void> acceptDelivery(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    await markOutForDelivery(
      orderId,
      driverId: driverId,
      driverName: driverName,
      driverPhone: driverPhone,
    );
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

  /// Resolves primary customer phone: direct order field first, then legacy note regex.
  static String? extractCustomerPhone(Order order) {
    final direct = (order.customerPhone ?? '').trim();
    if (direct.isNotEmpty) {
      return direct.replaceAll(RegExp(r'[\s\-]'), '');
    }
    final note = order.note ?? '';
    final match = RegExp(r'Phone:\s*([+\d][\d\s\-]{6,})').firstMatch(note);
    if (match != null) {
      return match.group(1)!.replaceAll(RegExp(r'[\s\-]'), '');
    }
    return null;
  }

  /// Resolves optional backup phone: direct order field first, then legacy note regex.
  static String? extractBackupPhone(Order order) {
    final direct = (order.customerBackupPhone ?? '').trim();
    if (direct.isNotEmpty) {
      return direct.replaceAll(RegExp(r'[\s\-]'), '');
    }
    final note = order.note ?? '';
    final match = RegExp(r'Backup:\s*([+\d][\d\s\-]{6,})').firstMatch(note);
    if (match != null) {
      return match.group(1)!.replaceAll(RegExp(r'[\s\-]'), '');
    }
    return null;
  }

  /// Builds a Google Maps turn-by-turn URL when both coordinates exist.
  static String? googleMapsNavigationUrl(Order order) {
    final lat = order.deliveryLat;
    final lng = order.deliveryLng;
    if (lat == null || lng == null || lat.isNaN || lng.isNaN) {
      return null;
    }
    return 'https://www.google.com/maps/dir/?api=1&destination=$lat,$lng';
  }

  Future<void> completeDelivery(String orderId, {String? driverId}) async {
    await _ref.read(ordersProvider.notifier).advanceStatus(
          orderId,
          OrderStatus.completed,
          byDriver: true,
        );
    final resolvedDriverId =
        driverId ?? _ref.read(authProvider).profile?.uid ?? '';
    if (resolvedDriverId.isNotEmpty) {
      await _ref
          .read(userRepositoryProvider)
          .recordDriverDeliveryComplete(resolvedDriverId);
    }
  }

  Future<void> setAvailability(String uid, bool isAvailable) async {
    if (uid.isEmpty || uid.startsWith('preview-') || uid == 'driver_demo') {
      return;
    }
    await _ref.read(userRepositoryProvider).setDriverAvailability(
          uid,
          isAvailable,
        );
  }

  StreamSubscription<LatLng>? _liveGpsSub;
  String? _liveGpsOrderId;
  DateTime? _lastGpsPushAt;

  bool get isLiveGpsActive => _liveGpsSub != null;
  String? get liveGpsOrderId => _liveGpsOrderId;

  Future<bool> startLiveGpsTracking(
    String orderId, {
    Duration minPushInterval = const Duration(seconds: 4),
    void Function(LatLng pos)? onPositionUpdated,
    void Function(Object error)? onError,
  }) async {
    await stopLiveGpsTracking();
    final locSvc = _ref.read(locationServiceProvider);
    final outcome = await locSvc.detectCurrentLocation();
    if (!outcome.isSuccess && outcome.status != GpsLocationStatus.error) {
      return false;
    }
    if (outcome.coordinates != null) {
      try {
        await _ref.read(orderRepositoryProvider).updateRiderLocation(
              orderId,
              outcome.coordinates!.latitude,
              outcome.coordinates!.longitude,
            );
        _lastGpsPushAt = DateTime.now();
        onPositionUpdated?.call(outcome.coordinates!);
      } catch (e) {
        onError?.call(e);
      }
    }

    _liveGpsOrderId = orderId;
    _liveGpsSub = locSvc.watchPositionStream().listen(
      (pos) async {
        final now = DateTime.now();
        if (_lastGpsPushAt != null &&
            now.difference(_lastGpsPushAt!) < minPushInterval) {
          return;
        }
        _lastGpsPushAt = now;
        try {
          await _ref.read(orderRepositoryProvider).updateRiderLocation(
                orderId,
                pos.latitude,
                pos.longitude,
              );
          onPositionUpdated?.call(pos);
        } catch (e) {
          onError?.call(e);
        }
      },
      onError: (Object err) {
        onError?.call(err);
      },
    );
    return true;
  }

  Future<void> stopLiveGpsTracking() async {
    await _liveGpsSub?.cancel();
    _liveGpsSub = null;
    _liveGpsOrderId = null;
    _lastGpsPushAt = null;
  }
}

final driverProvider = Provider<DriverNotifier>((ref) {
  final notifier = DriverNotifier(ref);
  ref.onDispose(() {
    unawaited(notifier.stopLiveGpsTracking());
  });
  return notifier;
});
