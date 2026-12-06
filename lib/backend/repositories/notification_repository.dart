import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart' hide Order;
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/core/utils.dart';
import 'user_repository.dart';

/// Configuration for optional free external FCM push relay (e.g. Cloudflare Worker)
/// holding the Firebase Service Account server-side (never stored in app binaries).
class PushRelayConfig {
  PushRelayConfig._();

  static const String webhookUrl = String.fromEnvironment(
    'FCM_PUSH_WEBHOOK_URL',
    defaultValue: '',
  );

  static const String webhookToken = String.fromEnvironment(
    'FCM_PUSH_WEBHOOK_TOKEN',
    defaultValue: '',
  );

  static String _runtimeUrl = '';
  static String _runtimeToken = '';

  static String get effectiveUrl =>
      _runtimeUrl.isNotEmpty ? _runtimeUrl : webhookUrl.trim();

  static String get effectiveToken =>
      _runtimeToken.isNotEmpty ? _runtimeToken : webhookToken.trim();

  static bool get isConfigured => effectiveUrl.isNotEmpty;

  @visibleForTesting
  static void setRuntimeRelayForTest({required String url, String token = ''}) {
    _runtimeUrl = url.trim();
    _runtimeToken = token.trim();
  }

  @visibleForTesting
  static void clearRuntimeRelayForTest() {
    _runtimeUrl = '';
    _runtimeToken = '';
  }
}

class NotificationRepository {
  NotificationRepository({
    FirebaseMessaging? messaging,
    UserRepository? userRepository,
    FirebaseFirestore? firestore,
    http.Client? httpClient,
  })  : _messaging = messaging,
        _userRepository = userRepository,
        _firestore = firestore,
        _httpClient = httpClient;

  final FirebaseMessaging? _messaging;
  final UserRepository? _userRepository;
  final FirebaseFirestore? _firestore;
  final http.Client? _httpClient;

  static final Map<String, AppNotification> _localNotifications = {};
  static final StreamController<Map<String, AppNotification>>
      _localNotificationsController =
      StreamController<Map<String, AppNotification>>.broadcast();
  static final Set<String> _dispatchedEventIds = {};

  @visibleForTesting
  static void clearLocalNotificationsForTesting() {
    _localNotifications.clear();
    _dispatchedEventIds.clear();
    if (!_localNotificationsController.isClosed) {
      _localNotificationsController.add(const {});
    }
  }

  FirebaseMessaging get messaging => _messaging ?? FirebaseMessaging.instance;

  CollectionReference<Map<String, dynamic>>? get _notifCol {
    if (_firestore != null) {
      return _firestore.collection('notifications');
    }
    try {
      if (Firebase.apps.isNotEmpty) {
        return FirebaseFirestore.instance.collection('notifications');
      }
    } catch (_) {}
    return null;
  }

  /// N1: Request push notification permission
  Future<NotificationSettings> requestPermission() async {
    try {
      return await messaging.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (e) {
      throw ValidationFailure('Failed to request notification permission: $e');
    }
  }

  /// N2: Register and persist FCM token
  Future<String?> registerToken(String uid) async {
    try {
      final token = await messaging.getToken();
      if (token != null && _userRepository != null) {
        await _userRepository.saveFcmToken(uid, token);
      }
      return token;
    } catch (e) {
      throw ValidationFailure('Failed to register FCM token: $e');
    }
  }

  /// N2: Listen to token refreshes
  Stream<String> watchTokenRefresh() {
    return messaging.onTokenRefresh;
  }

  static String deterministicDocId({
    required String orderId,
    required String type,
    required String recipientTarget,
    String? suffix,
  }) {
    final safeOrder = orderId.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final safeType = type.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final safeTarget =
        recipientTarget.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    final cleanSuffix = suffix?.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return (cleanSuffix != null && cleanSuffix.isNotEmpty)
        ? '${safeOrder}_${safeType}_${safeTarget}_$cleanSuffix'
        : '${safeOrder}_${safeType}_$safeTarget';
  }

  Future<void> _createIdempotentNotification(
    AppNotification notification, {
    String? idSuffix,
  }) async {
    final docId = deterministicDocId(
      orderId: notification.orderId,
      type: notification.type,
      recipientTarget: notification.recipientTarget,
      suffix: idSuffix,
    );
    if (_dispatchedEventIds.contains(docId)) return;

    final col = _notifCol;
    if (col == null) {
      _dispatchedEventIds.add(docId);
      if (_localNotifications.containsKey(docId)) return;
      _localNotifications[docId] = notification.copyWith(
        id: docId,
        createdAt: notification.createdAt ?? DateTime.now(),
      );
      if (!_localNotificationsController.isClosed) {
        _localNotificationsController
            .add(Map.unmodifiable(_localNotifications));
      }
      return;
    }

    final payload = notification.toMap();
    payload['createdAt'] = FieldValue.serverTimestamp();
    payload['isRead'] = false;

    try {
      await col.doc(docId).set(payload);
      _dispatchedEventIds.add(docId);
      unawaited(_forwardToExternalPushRelay(notification, docId));
    } on FirebaseException catch (e) {
      if (e.code == 'already-exists') {
        _dispatchedEventIds.add(docId);
        return;
      }
      debugPrint('[Notifications] Failed creating notification $docId (${e.code}): ${e.message}');
    } catch (e) {
      debugPrint('[Notifications] Failed creating notification $docId: $e');
    }
  }

  Future<void> _forwardToExternalPushRelay(
    AppNotification notification,
    String docId,
  ) async {
    if (!PushRelayConfig.isConfigured) return;
    final client = _httpClient ?? http.Client();
    final ownsClient = _httpClient == null;
    try {
      final uri = Uri.parse(PushRelayConfig.effectiveUrl);
      await client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              if (PushRelayConfig.effectiveToken.isNotEmpty)
                'Authorization': 'Bearer ${PushRelayConfig.effectiveToken}',
            },
            body: jsonEncode({
              'notificationId': docId,
              'orderId': notification.orderId,
              'type': notification.type,
              'recipientId': notification.recipientId,
              'recipientRole': notification.recipientRole,
              'recipientTarget': notification.recipientTarget,
              'title': notification.title,
              'message': notification.message,
            }),
          )
          .timeout(const Duration(seconds: 6));
    } catch (e) {
      debugPrint('[PushRelay] Relay dispatch failed: $e');
    } finally {
      if (ownsClient) client.close();
    }
  }

  /// Dispatches least-privilege, role-scoped notifications for a single order event.
  Future<void> dispatchOrderEventNotifications({
    required Order order,
    required String eventType,
    String? actorId,
    String? actorRole,
    String? cancelReason,
    String? failureReason,
    double? refundAmount,
    String? previousDriverId,
  }) async {
    final code = order.shortCode;
    final customerUid = order.userId.trim();
    final notifications = <(AppNotification, String?)>[];

    switch (eventType) {
      case NotificationEventType.orderReceived:
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.orderReceived,
              title: 'Order $code Received',
              message:
                  'We received your ${order.type.value} order (${peso(order.total)}).',
              actorId: actorId ?? customerUid,
              actorRole: actorRole ?? 'customer',
              orderType: order.type.value,
            ),
            null,
          ));
        }
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'staff',
            recipientTarget: 'role:staff',
            orderId: order.id,
            type: NotificationEventType.orderReceived,
            title: 'New Order $code',
            message:
                '${order.userName.isNotEmpty ? order.userName : 'Customer'} placed a ${order.type.value} order (${peso(order.total)}).',
            actorId: actorId ?? customerUid,
            actorRole: actorRole ?? 'customer',
            orderType: order.type.value,
          ),
          null,
        ));
        break;

      case NotificationEventType.paymentPaid:
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.paymentPaid,
              title: 'Payment Confirmed ($code)',
              message:
                  '${order.payment.label} payment of ${peso(order.total)} was confirmed.',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            null,
          ));
        }
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'staff',
            recipientTarget: 'role:staff',
            orderId: order.id,
            type: NotificationEventType.paymentPaid,
            title: 'Payment Verified ($code)',
            message:
                '${order.payment.label} (${peso(order.total)}) confirmed for ${order.userName.isNotEmpty ? order.userName : 'customer'}.',
            actorId: actorId,
            actorRole: actorRole,
            orderType: order.type.value,
          ),
          null,
        ));
        break;

      case NotificationEventType.paymentFailed:
        final cleanFail = (failureReason ?? '').trim().isNotEmpty
            ? failureReason!.trim()
            : 'Payment authorization failed.';
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.paymentFailed,
              title: 'Payment Failed ($code)',
              message: '$cleanFail Tap to retry payment.',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            null,
          ));
        }
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'admin',
            recipientTarget: 'role:admin',
            orderId: order.id,
            type: NotificationEventType.paymentFailed,
            title: 'Payment Failure Alert ($code)',
            message:
                '${order.payment.label} payment failed (${peso(order.total)}): $cleanFail',
            actorId: actorId,
            actorRole: actorRole,
            orderType: order.type.value,
          ),
          null,
        ));
        break;

      case NotificationEventType.orderPreparing:
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.orderPreparing,
              title: 'Preparing Order $code',
              message: 'Our baristas are preparing your order now.',
              actorId: actorId,
              actorRole: actorRole ?? 'staff',
              orderType: order.type.value,
            ),
            null,
          ));
        }
        break;

      case NotificationEventType.orderReady:
        if (customerUid.isNotEmpty) {
          final readyMsg = switch (order.type) {
            OrderType.delivery =>
              'Your order is packed and awaiting a delivery rider.',
            OrderType.dineIn =>
              'Your order is ready and will be served to ${order.tableNo ?? 'your table'}.',
            OrderType.pickup =>
              'Your order is ready for pickup at ${order.branchName ?? 'CafeGO'}.',
          };
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.orderReady,
              title: 'Order $code Ready',
              message: readyMsg,
              actorId: actorId,
              actorRole: actorRole ?? 'staff',
              orderType: order.type.value,
            ),
            null,
          ));
        }
        if (order.type == OrderType.delivery) {
          final phone = (order.customerPhone ?? '').trim();
          notifications.add((
            AppNotification(
              id: '',
              recipientId: null,
              recipientRole: 'driver',
              recipientTarget: 'role:driver',
              orderId: order.id,
              type: NotificationEventType.orderReady,
              title: 'New Delivery Ready ($code)',
              message:
                  '${order.userName.isNotEmpty ? order.userName : 'Customer'} • ${order.address ?? 'Delivery location'} • ${peso(order.total)} (${order.payment.label}).',
              actorId: actorId,
              actorRole: actorRole ?? 'staff',
              orderType: order.type.value,
              deliveryAddress: order.address,
              customerPhone: phone.isNotEmpty ? phone : null,
              deliveryLat: order.deliveryLat,
              deliveryLng: order.deliveryLng,
            ),
            null,
          ));
        }
        break;

      case NotificationEventType.driverAssigned:
      case NotificationEventType.driverReassigned:
        final newDriverId = (order.driverId ?? '').trim();
        final riderLabel = (order.driverName ?? '').trim().isNotEmpty
            ? order.driverName!.trim()
            : 'Delivery Rider';
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: eventType,
              title: 'Rider Assigned ($code)',
              message: '$riderLabel has accepted your delivery.',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            newDriverId.isNotEmpty ? newDriverId : null,
          ));
        }
        if (newDriverId.isNotEmpty) {
          final phone = (order.customerPhone ?? '').trim();
          notifications.add((
            AppNotification(
              id: '',
              recipientId: newDriverId,
              recipientRole: 'driver',
              recipientTarget: newDriverId,
              orderId: order.id,
              type: eventType,
              title: 'Assigned Delivery $code',
              message:
                  'Deliver to ${order.address ?? 'customer location'}${phone.isNotEmpty ? ' • Call $phone' : ''}.',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
              deliveryAddress: order.address,
              customerPhone: phone.isNotEmpty ? phone : null,
              deliveryLat: order.deliveryLat,
              deliveryLng: order.deliveryLng,
            ),
            newDriverId,
          ));
        }
        final prev = (previousDriverId ?? '').trim();
        if (prev.isNotEmpty && prev != newDriverId) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: prev,
              recipientRole: 'driver',
              recipientTarget: prev,
              orderId: order.id,
              type: NotificationEventType.driverReassigned,
              title: 'Delivery Reassigned ($code)',
              message: 'Order $code was reassigned to another driver.',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            prev,
          ));
        }
        break;

      case NotificationEventType.outForDelivery:
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.outForDelivery,
              title: 'Order Picked Up & On the Way ($code)',
              message:
                  '${(order.driverName ?? '').trim().isNotEmpty ? order.driverName : 'Your rider'} has picked up your order and is on the way to ${order.address ?? 'your location'}.',
              actorId: actorId,
              actorRole: actorRole ?? 'driver',
              orderType: order.type.value,
            ),
            null,
          ));
        }
        break;

      case NotificationEventType.orderCompleted:
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.orderCompleted,
              title: order.type == OrderType.delivery
                  ? 'Order $code Delivered'
                  : 'Order $code Completed',
              message: 'Thank you for ordering with CafeGO!',
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            null,
          ));
        }
        break;

      case NotificationEventType.orderCancelled:
        final roleLabel = switch (
            (actorRole ?? order.cancelledByRole ?? 'customer').toLowerCase()) {
          'admin' => 'Admin',
          'staff' => 'Staff',
          _ => 'Customer',
        };
        final reasonText = (cancelReason ?? order.cancelReason ?? '').trim();
        final reasonSuffix =
            reasonText.isNotEmpty ? ' Reason: $reasonText' : '';

        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: NotificationEventType.orderCancelled,
              title: 'Order $code Cancelled',
              message: 'Cancelled by $roleLabel.$reasonSuffix',
              actorId: actorId ?? order.cancelledBy,
              actorRole: roleLabel.toLowerCase(),
              orderType: order.type.value,
            ),
            null,
          ));
        }
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'staff',
            recipientTarget: 'role:staff',
            orderId: order.id,
            type: NotificationEventType.orderCancelled,
            title: 'Order $code Cancelled by $roleLabel',
            message:
                '${order.userName.isNotEmpty ? order.userName : 'Customer'}\'s order ($code) was cancelled.$reasonSuffix',
            actorId: actorId ?? order.cancelledBy,
            actorRole: roleLabel.toLowerCase(),
            orderType: order.type.value,
          ),
          null,
        ));
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'admin',
            recipientTarget: 'role:admin',
            orderId: order.id,
            type: NotificationEventType.orderCancelled,
            title: 'Order $code Cancelled ($roleLabel)',
            message:
                'Cancelled by $roleLabel — ${order.userName.isNotEmpty ? order.userName : 'Customer'} (${peso(order.total)}).$reasonSuffix',
            actorId: actorId ?? order.cancelledBy,
            actorRole: roleLabel.toLowerCase(),
            orderType: order.type.value,
          ),
          null,
        ));
        final drvId = (previousDriverId ?? order.driverId ?? '').trim();
        if (drvId.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: drvId,
              recipientRole: 'driver',
              recipientTarget: drvId,
              orderId: order.id,
              type: NotificationEventType.orderCancelled,
              title: 'Assigned Delivery Cancelled ($code)',
              message:
                  'Delivery to ${order.address ?? 'customer'} was cancelled by $roleLabel.$reasonSuffix',
              actorId: actorId ?? order.cancelledBy,
              actorRole: roleLabel.toLowerCase(),
              orderType: order.type.value,
              deliveryAddress: order.address,
            ),
            drvId,
          ));
        }
        break;

      case NotificationEventType.refundPending:
      case NotificationEventType.refundRefunded:
      case NotificationEventType.refundFailed:
        final amount = refundAmount ?? order.refundAmount ?? order.total;
        final amountStr = peso(amount);
        final statusLabel = switch (eventType) {
          NotificationEventType.refundRefunded => 'Refunded ($amountStr)',
          NotificationEventType.refundFailed => 'Refund Failed ($amountStr)',
          _ => 'Refund Pending ($amountStr)',
        };
        final customerMsg = switch (eventType) {
          NotificationEventType.refundRefunded =>
            'Your refund of $amountStr for cancelled order $code has been processed.',
          NotificationEventType.refundFailed =>
            'Refund of $amountStr for order $code failed. Our admin team has been alerted.',
          _ => 'Your refund of $amountStr for order $code is pending.',
        };
        if (customerUid.isNotEmpty) {
          notifications.add((
            AppNotification(
              id: '',
              recipientId: customerUid,
              recipientRole: 'customer',
              recipientTarget: customerUid,
              orderId: order.id,
              type: eventType,
              title: '$statusLabel — $code',
              message: customerMsg,
              actorId: actorId,
              actorRole: actorRole,
              orderType: order.type.value,
            ),
            null,
          ));
        }
        notifications.add((
          AppNotification(
            id: '',
            recipientId: null,
            recipientRole: 'admin',
            recipientTarget: 'role:admin',
            orderId: order.id,
            type: eventType,
            title: 'Admin: $statusLabel ($code)',
            message:
                '${order.userName.isNotEmpty ? order.userName : 'Customer'} (${order.payment.label}, $amountStr)${failureReason != null && failureReason.trim().isNotEmpty ? ' — ${failureReason.trim()}' : ''}.',
            actorId: actorId,
            actorRole: actorRole,
            orderType: order.type.value,
          ),
          null,
        ));
        break;
    }

    for (final (notif, suffix) in notifications) {
      await _createIdempotentNotification(notif, idSuffix: suffix);
    }
  }

  /// Watches real-time notifications strictly for the current signed-in user & role.
  Stream<List<AppNotification>> watchNotificationsForUser({
    required String uid,
    required String role,
  }) {
    final cleanUid = uid.trim();
    final cleanRole = role.trim().toLowerCase();
    if (cleanUid.isEmpty) return Stream.value(const []);

    final targets = <String>[cleanUid];
    if (cleanRole == 'staff') {
      targets.add('role:staff');
    } else if (cleanRole == 'admin') {
      targets.add('role:admin');
    } else if (cleanRole == 'driver') {
      targets.add('role:driver');
    }

    return Stream<List<AppNotification>>.multi((controller) {
      final col = _notifCol;
      final latestByTarget = <String, List<AppNotification>>{};
      final emittedTargets = <String>{};
      final subs = <StreamSubscription<dynamic>>[];

      void emit() {
        if (controller.isClosed) return;
        if (col != null && emittedTargets.length < targets.length) return;
        final combined = <String, AppNotification>{};
        if (col == null) {
          for (final entry in _localNotifications.entries) {
            if (targets.contains(entry.value.recipientTarget)) {
              combined[entry.key] = entry.value;
            }
          }
        } else {
          for (final list in latestByTarget.values) {
            for (final n in list) {
              combined[n.id] = n;
            }
          }
        }
        final sorted = combined.values.toList()
          ..sort((a, b) => (b.createdAt ?? DateTime(0))
              .compareTo(a.createdAt ?? DateTime(0)));
        controller.add(sorted);
      }

      if (col == null) {
        emit();
        subs.add(_localNotificationsController.stream.listen((_) => emit()));
      } else {
        for (final target in targets) {
          subs.add(
            col
                .where('recipientTarget', isEqualTo: target)
                .snapshots()
                .listen(
                  (snap) {
                    emittedTargets.add(target);
                    latestByTarget[target] =
                        snap.docs.map(AppNotification.fromFirestore).toList();
                    emit();
                  },
                  onError: (e) {
                    debugPrint('[Notifications] Stream error for target $target: $e');
                    emittedTargets.add(target);
                    latestByTarget[target] = const [];
                    emit();
                  },
                ),
          );
        }
      }

      controller.onCancel = () async {
        for (final sub in subs) {
          await sub.cancel();
        }
      };
    });
  }

  Future<void> markAsRead(String notificationId) async {
    final now = DateTime.now();
    final local = _localNotifications[notificationId];
    if (local != null && !local.isRead) {
      _localNotifications[notificationId] = local.copyWith(
        isRead: true,
        readAt: now,
      );
      if (!_localNotificationsController.isClosed) {
        _localNotificationsController
            .add(Map.unmodifiable(_localNotifications));
      }
    }

    final col = _notifCol;
    if (col == null) return;
    await col.doc(notificationId).update({
      'isRead': true,
      'readAt': FieldValue.serverTimestamp(),
    });
  }

  Future<void> markAllAsRead(List<AppNotification> items) async {
    for (final item in items) {
      if (!item.isRead) {
        await markAsRead(item.id);
      }
    }
  }

  Future<void> deleteNotification(String notificationId) async {
    final cleanId = notificationId.trim();
    if (cleanId.isEmpty) return;

    final removed = _localNotifications.remove(cleanId);
    _dispatchedEventIds.remove(cleanId);
    if (removed != null && !_localNotificationsController.isClosed) {
      _localNotificationsController.add(Map.unmodifiable(_localNotifications));
    }

    final col = _notifCol;
    if (col == null) return;
    await col.doc(cleanId).delete();
  }

  Future<void> clearAllNotifications(List<AppNotification> items) async {
    if (items.isEmpty) return;

    var removedAnyLocal = false;
    final ids = <String>[];
    for (final item in items) {
      final id = item.id.trim();
      if (id.isEmpty) continue;
      ids.add(id);
      if (_localNotifications.remove(id) != null) {
        removedAnyLocal = true;
      }
      _dispatchedEventIds.remove(id);
    }
    if (removedAnyLocal && !_localNotificationsController.isClosed) {
      _localNotificationsController.add(Map.unmodifiable(_localNotifications));
    }

    final col = _notifCol;
    if (col == null || ids.isEmpty) return;

    final fs = col.firestore;
    const chunkSize = 400;
    for (int i = 0; i < ids.length; i += chunkSize) {
      final end = (i + chunkSize) > ids.length ? ids.length : (i + chunkSize);
      final batch = fs.batch();
      for (final id in ids.sublist(i, end)) {
        batch.delete(col.doc(id));
      }
      await batch.commit();
    }
  }
}
