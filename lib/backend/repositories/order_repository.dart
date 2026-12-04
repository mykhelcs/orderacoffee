import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart' hide Order;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';
import 'package:latlong2/latlong.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import '../models/cart_line.dart';
import '../models/order.dart';
import '../services/location_service.dart';
import 'cart_repository.dart';
import 'menu_repository.dart';

typedef OnlineRefundExecutor = Future<
    ({bool succeeded, String? refundId, String? failureReason})> Function(
  Order order,
);

class CancelOrderResult {
  const CancelOrderResult({
    required this.order,
    this.refundProcessed = false,
    this.refundFailed = false,
    this.refundAmount,
    this.priorDriverId,
  });

  final Order order;
  final bool refundProcessed;
  final bool refundFailed;
  final double? refundAmount;
  final String? priorDriverId;
}

class OrderRepository {
  OrderRepository({
    FirebaseFirestore? firestore,
  }) : _firestore = firestore;

  final FirebaseFirestore? _firestore;

  // In-memory & SharedPreferences-backed fallback order store for resilient
  // offline / preview / Google-fallback execution.
  static const String _prefsOrdersKey = 'cafego_local_orders_v1';
  static final Map<String, Order> _fallbackOrders = {};
  static final Set<String> _unsyncedOrderIds = {};
  static final StreamController<Map<String, Order>> _fallbackOrdersController =
      StreamController<Map<String, Order>>.broadcast();
  static Timer? _autoSyncTimer;
  static bool _prefsLoaded = false;
  static final Map<String, Set<String>> _manualOccupiedTables = {};
  static final Set<String> _releasedOrderIds = {};

  static bool isTableOccupiedForBranch(
    String branchId,
    String tableNo,
    List<Order> orders,
  ) {
    final trimmed = tableNo.trim();
    if (trimmed.isEmpty || trimmed == 'Open Seating') {
      return false;
    }
    if (_manualOccupiedTables[branchId]?.contains(trimmed) ?? false) {
      return true;
    }
    return orders.any(
      (o) =>
          o.type == OrderType.dineIn &&
          (o.branchId == null || o.branchId == branchId) &&
          o.tableNo == trimmed &&
          o.status != OrderStatus.completed &&
          o.status != OrderStatus.cancelled &&
          !o.tableReleased &&
          !_releasedOrderIds.contains(o.id),
    );
  }

  static void clearTableOccupancyForTesting() {
    _manualOccupiedTables.clear();
    _releasedOrderIds.clear();
    _notifyFallback();
  }

  Future<void> markTableAvailable({
    required String branchId,
    required String tableNo,
    String? orderId,
  }) async {
    await _ensureFallbackLoaded();
    _manualOccupiedTables[branchId]?.remove(tableNo);
    if (orderId != null && orderId.isNotEmpty) {
      _releasedOrderIds.add(orderId);
    }

    var localChanged = false;
    final matchingIds = <String>[];
    for (final entry in _fallbackOrders.entries) {
      final o = entry.value;
      final matchesOrder =
          (orderId != null && orderId.isNotEmpty && o.id == orderId) ||
          (o.type == OrderType.dineIn &&
              (o.branchId == null || o.branchId == branchId) &&
              o.tableNo == tableNo &&
              o.status != OrderStatus.completed &&
              o.status != OrderStatus.cancelled);
      if (matchesOrder && !o.tableReleased) {
        _releasedOrderIds.add(o.id);
        _fallbackOrders[entry.key] = o.copyWith(
          tableReleased: true,
          updatedAt: DateTime.now(),
        );
        matchingIds.add(o.id);
        localChanged = true;
      }
    }

    _notifyFallback();
    if (localChanged && _ordersCol == null) {
      unawaited(_saveFallbackOrdersToPrefs());
    }

    final col = _ordersCol;
    if (col != null) {
      if (orderId != null && orderId.isNotEmpty) {
        try {
          await col.doc(orderId).update({
            'tableReleased': true,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        } catch (_) {}
      }
      try {
        final snap = await col.where('tableNo', isEqualTo: tableNo).get();
        for (final doc in snap.docs) {
          final data = doc.data();
          final docBranch = data['branchId'] as String?;
          final docType = data['type'] as String? ?? '';
          final docStatus = data['status'] as String? ?? 'received';
          final isBranchMatch = docBranch == null || docBranch == branchId;
          final isActive = docType == OrderType.dineIn.value &&
              docStatus != OrderStatus.completed.name &&
              docStatus != OrderStatus.cancelled.name;
          if (isBranchMatch && isActive && data['tableReleased'] != true) {
            _releasedOrderIds.add(doc.id);
            await doc.reference.update({
              'tableReleased': true,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }
        }
      } catch (_) {}
    }
  }

  Future<void> setManualTableOccupied({
    required String branchId,
    required String tableNo,
    required bool occupied,
  }) async {
    if (occupied) {
      _manualOccupiedTables
          .putIfAbsent(branchId, () => <String>{})
          .add(tableNo);
      _notifyFallback();
    } else {
      await markTableAvailable(branchId: branchId, tableNo: tableNo);
    }
  }

  static void _notifyFallback() {
    if (!_fallbackOrdersController.isClosed) {
      _fallbackOrdersController.add(Map.unmodifiable(_fallbackOrders));
    }
  }

  static Map<String, dynamic> _orderToJsonMap(Order order) {
    final map = order.toMap();
    map['id'] = order.id;
    if (order.createdAt != null) {
      map['createdAt'] = order.createdAt!.toIso8601String();
    } else {
      map.remove('createdAt');
    }
    if (order.updatedAt != null) {
      map['updatedAt'] = order.updatedAt!.toIso8601String();
    } else {
      map.remove('updatedAt');
    }
    return map;
  }

  static bool get _canUseSharedPreferences {
    try {
      final bindingName = WidgetsBinding.instance.runtimeType.toString();
      if (bindingName.contains('TestWidgetsFlutterBinding') ||
          bindingName.contains('AutomatedTestWidgetsFlutterBinding')) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> _saveFallbackOrdersToPrefs() async {
    if (!_canUseSharedPreferences) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(
        _fallbackOrders.values.map(_orderToJsonMap).toList(),
      );
      await prefs.setString(_prefsOrdersKey, encoded);
    } catch (_) {
      // Ignore in non-UI unit test environments without binding/prefs mock
    }
  }

  Future<void> _ensureFallbackLoaded() async {
    if (_firestore != null || _prefsLoaded || !_canUseSharedPreferences) return;
    _prefsLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsOrdersKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw) as List<dynamic>;
      bool changed = false;
      for (final item in decoded) {
        if (item is Map) {
          final map = Map<String, dynamic>.from(item);
          final id = map['id'] as String? ?? '';
          if (id.isNotEmpty && !_fallbackOrders.containsKey(id)) {
            _fallbackOrders[id] = Order.fromMap(map, id: id);
            changed = true;
          }
        }
      }
      if (changed) {
        _notifyFallback();
      }
    } catch (_) {
      // Safe no-op in tests without SharedPreferences mock
    }
  }

  /// Starts a periodic background sync worker that flushes pending orders
  /// to Cloud Firestore automatically every 10 seconds without user intervention.
  static void startPeriodicAutoSync() {
    _autoSyncTimer?.cancel();
    _autoSyncTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (_unsyncedOrderIds.isNotEmpty) {
        OrderRepository().syncPendingOrdersToFirestore();
      }
    });
  }

  String? get _currentAuthUid {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// Syncs any locally created orders up to Cloud Firestore.
  Future<int> syncPendingOrdersToFirestore({String? onlyForUserId}) async {
    await _ensureFallbackLoaded();
    final col = _ordersCol;
    if (col == null || _unsyncedOrderIds.isEmpty) return 0;

    final scopedUid = onlyForUserId ?? _currentAuthUid;
    int syncedCount = 0;
    final idsToSync = List<String>.from(_unsyncedOrderIds);

    for (final orderId in idsToSync) {
      final order = _fallbackOrders[orderId];
      if (order == null) continue;
      if (scopedUid != null &&
          scopedUid.isNotEmpty &&
          order.userId != scopedUid) {
        continue;
      }

      try {
        await col.doc(order.id).set(order.toMap(), SetOptions(merge: true));
        _unsyncedOrderIds.remove(orderId);
        syncedCount++;
        debugPrint(
            '[Firebase Sync] Order ${order.id} pushed to Cloud Firestore for user ${order.userId}!');
      } catch (e) {
        debugPrint(
            '[Firebase Sync] Failed to push order ${order.id} to Firestore: $e');
      }
    }

    return syncedCount;
  }

  FirebaseFirestore? get firestore {
    if (_firestore != null) return _firestore;
    try {
      return FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  CollectionReference<Map<String, dynamic>>? get _ordersCol {
    final fs = firestore;
    if (fs == null) return null;
    return fs.collection('orders');
  }

  /// Pre-allocates a deterministic Firestore document ID (or local order ID fallback)
  /// so external payment sessions reference the exact persisted order ID.
  String allocateOrderId() {
    final col = _ordersCol;
    if (col != null) {
      return col.doc().id;
    }
    return 'ORD-${DateTime.now().millisecondsSinceEpoch % 100000}';
  }

  /// Merges Firestore snapshot orders with local fallback orders.
  List<Order> _mergeOrders(List<Order> firestoreList) {
    final map = <String, Order>{};
    for (final o in firestoreList) {
      map[o.id] = o;
    }
    for (final entry in _fallbackOrders.entries) {
      if (!map.containsKey(entry.key) ||
          _unsyncedOrderIds.contains(entry.key)) {
        map[entry.key] = entry.value;
      }
    }
    return map.values.toList();
  }

  int _compareNewestFirst(Order a, Order b) {
    final aTime = a.createdAt ?? a.updatedAt ?? DateTime(0);
    final bTime = b.createdAt ?? b.updatedAt ?? DateTime(0);
    return bTime.compareTo(aTime);
  }

  Never _rethrowFirestoreError(Object error, String action) {
    final unwrapped = unwrapBoxedError(error);
    if (unwrapped is AppException) throw unwrapped;
    if (unwrapped is FirebaseException) {
      if (unwrapped.code == 'permission-denied') {
        throw PermissionFailure(
          'Database permission denied while $action: ${unwrapped.message ?? unwrapped.code}',
        );
      }
      if (unwrapped.code == 'not-found') {
        throw NotFoundFailure('Order not found while $action');
      }
      throw ValidationFailure(
        'Failed while $action: ${unwrapped.message ?? unwrapped.code}',
      );
    }
    throw ValidationFailure(
      'Failed while $action: ${formatErrorMessage(unwrapped)}',
    );
  }

  /// O1: Place order with automatic local fallback
  Future<String> placeOrder(OrderDraft draft, {String? orderId}) async {
    draft.validate();

    final selectedBranch = (draft.branchId != null && draft.branchId!.isNotEmpty)
        ? LocationService.findBranch(draft.branchId!)
        : LocationService.defaultBranch;
    final bLat = draft.branchLat ?? selectedBranch.lat;
    final bLng = draft.branchLng ?? selectedBranch.lng;
    final dLat =
        draft.deliveryLat ?? LocationService.defaultCustomerCoordinates.latitude;
    final dLng =
        draft.deliveryLng ?? LocationService.defaultCustomerCoordinates.longitude;

    final col = _ordersCol;
    if (col != null) {
      final docRef =
          (orderId != null && orderId.isNotEmpty) ? col.doc(orderId) : col.doc();
      try {
        await docRef.set({
          ...draft.toMap(),
          'branchId': draft.branchId ?? selectedBranch.id,
          'branchName': draft.branchName ?? selectedBranch.name,
          'branchLat': bLat,
          'branchLng': bLng,
          if (draft.type == OrderType.delivery) 'deliveryLat': dLat,
          if (draft.type == OrderType.delivery) 'deliveryLng': dLng,
          'deliveryPoolOpen': false,
          'driverId': null,
          'riderLat': bLat,
          'riderLng': bLng,
          'status': OrderStatus.received.name,
          'stampEarned': false,
          'createdAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
        debugPrint(
            '[Firebase Sync] Order ${docRef.id} successfully written to Cloud Firestore for user ${draft.userId} (${draft.userName})!');
        return docRef.id;
      } catch (e) {
        _rethrowFirestoreError(e, 'saving order');
      }
    }

    // Fallback: create resilient local order so checkout and tracking always succeed
    final fallbackId = (orderId != null && orderId.isNotEmpty)
        ? orderId
        : 'ORD-${DateTime.now().millisecondsSinceEpoch % 100000}';
    final now = DateTime.now();
    final localOrder = Order(
      id: fallbackId,
      userId: draft.userId,
      userName: draft.userName,
      userEmail: draft.userEmail,
      customerPhone: draft.customerPhone,
      customerBackupPhone: draft.customerBackupPhone,
      items: draft.items,
      subtotal: draft.subtotal,
      deliveryFee: draft.deliveryFee,
      discount: draft.discount,
      rewardCode: draft.rewardCode,
      total: draft.total,
      type: draft.type,
      tableNo: draft.tableNo,
      address: draft.address,
      payment: draft.payment,
      paymentStatus: draft.paymentStatus,
      status: OrderStatus.received,
      note: draft.note,
      paymongoCheckoutId: draft.paymongoCheckoutId,
      paymongoCheckoutUrl: draft.paymongoCheckoutUrl,
      paymongoPaymentId: draft.paymongoPaymentId,
      stripePaymentIntentId: draft.stripePaymentIntentId,
      stripePaymentId: draft.stripePaymentId,
      stripePaymentMethodId: draft.stripePaymentMethodId,
      stripePaymentFailureReason: draft.stripePaymentFailureReason,
      paidAt: draft.paidAt,
      branchId: draft.branchId ?? selectedBranch.id,
      branchName: draft.branchName ?? selectedBranch.name,
      branchLat: bLat,
      branchLng: bLng,
      deliveryLat: draft.type == OrderType.delivery ? dLat : null,
      deliveryLng: draft.type == OrderType.delivery ? dLng : null,
      riderLat: bLat,
      riderLng: bLng,
      stampEarned: false,
      pickupTime: draft.pickupTime,
      serveware: draft.serveware,
      createdAt: now,
      updatedAt: now,
    );

    _fallbackOrders[fallbackId] = localOrder;
    _unsyncedOrderIds.add(fallbackId);
    _notifyFallback();
    unawaited(_saveFallbackOrdersToPrefs());

    return fallbackId;
  }

  /// Updates the Stripe / PayMongo payment status & reference IDs.
  Future<void> updatePaymentStatus(
    String id,
    PaymentStatus paymentStatus, {
    String? paymongoCheckoutId,
    String? paymongoCheckoutUrl,
    String? paymongoPaymentId,
    String? stripePaymentIntentId,
    String? stripePaymentId,
    String? stripePaymentMethodId,
    String? stripePaymentFailureReason,
    DateTime? paidAt,
    String? userEmail,
  }) async {
    await _ensureFallbackLoaded();
    final cleanEmail = userEmail?.trim();
    final hasCleanEmail = cleanEmail != null && cleanEmail.isNotEmpty;
    final resolvedPaidAt = paidAt ??
        (paymentStatus == PaymentStatus.paid ? DateTime.now() : null);
    final local = _fallbackOrders[id];
    final col = _ordersCol;
    if (col != null) {
      try {
        await col.doc(id).update({
          'paymentStatus': paymentStatus.value,
          if (paymongoCheckoutId != null)
            'paymongoCheckoutId': paymongoCheckoutId,
          if (paymongoCheckoutUrl != null)
            'paymongoCheckoutUrl': paymongoCheckoutUrl,
          if (paymongoPaymentId != null) 'paymongoPaymentId': paymongoPaymentId,
          if (stripePaymentIntentId != null)
            'stripePaymentIntentId': stripePaymentIntentId,
          if (stripePaymentId != null) 'stripePaymentId': stripePaymentId,
          if (stripePaymentMethodId != null)
            'stripePaymentMethodId': stripePaymentMethodId,
          if (stripePaymentFailureReason != null)
            'stripePaymentFailureReason': stripePaymentFailureReason,
          if (paymentStatus == PaymentStatus.paid)
            'paidAt': paidAt != null
                ? Timestamp.fromDate(paidAt)
                : FieldValue.serverTimestamp(),
          if (hasCleanEmail) 'userEmail': cleanEmail,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } on FirebaseException catch (e) {
        if (e.code == 'permission-denied') {
          throw PermissionFailure(
            'Payment update permission denied: ${e.message ?? e.code}',
          );
        }
        if (e.code == 'not-found') {
          throw NotFoundFailure('Order not found in Cloud Firestore: $id');
        }
        throw ValidationFailure(
          'Failed to update payment status: ${e.message ?? e.code}',
        );
      } catch (e) {
        if (e is AppException) rethrow;
        throw ValidationFailure('Failed to update payment status: $e');
      }
    }

    if (local != null) {
      _fallbackOrders[id] = local.copyWith(
        paymentStatus: paymentStatus,
        paymongoCheckoutId: paymongoCheckoutId ?? local.paymongoCheckoutId,
        paymongoCheckoutUrl: paymongoCheckoutUrl ?? local.paymongoCheckoutUrl,
        paymongoPaymentId: paymongoPaymentId ?? local.paymongoPaymentId,
        stripePaymentIntentId:
            stripePaymentIntentId ?? local.stripePaymentIntentId,
        stripePaymentId: stripePaymentId ?? local.stripePaymentId,
        stripePaymentMethodId:
            stripePaymentMethodId ?? local.stripePaymentMethodId,
        stripePaymentFailureReason:
            stripePaymentFailureReason ?? local.stripePaymentFailureReason,
        paidAt: resolvedPaidAt ?? local.paidAt,
        userEmail: hasCleanEmail ? cleanEmail : local.userEmail,
        updatedAt: DateTime.now(),
      );
      if (col == null) {
        _unsyncedOrderIds.add(id);
        unawaited(_saveFallbackOrdersToPrefs());
      }
      _notifyFallback();
    }
  }

  /// Persists verified digital receipt email delivery metadata.
  Future<void> updateReceiptEmailStatus(
    String id, {
    String? receiptSentTo,
    DateTime? receiptSentAt,
    required String receiptEmailStatus,
  }) async {
    await _ensureFallbackLoaded();
    final cleanEmail = receiptSentTo?.trim();
    final hasCleanEmail = cleanEmail != null && cleanEmail.isNotEmpty;
    final resolvedSentAt = receiptEmailStatus == 'sent'
        ? (receiptSentAt ?? DateTime.now())
        : null;

    final local = _fallbackOrders[id];
    if (local != null) {
      _fallbackOrders[id] = local.copyWith(
        userEmail: hasCleanEmail ? cleanEmail : local.userEmail,
        receiptSentTo: hasCleanEmail ? cleanEmail : local.receiptSentTo,
        receiptSentAt: resolvedSentAt ?? local.receiptSentAt,
        receiptEmailStatus: receiptEmailStatus,
        updatedAt: DateTime.now(),
      );
      if (_ordersCol == null) {
        _unsyncedOrderIds.add(id);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(id);
      }
      _notifyFallback();
    }

    final col = _ordersCol;
    if (col == null) return;
    try {
      await col.doc(id).update({
        if (hasCleanEmail) ...{
          'userEmail': cleanEmail,
          'receiptSentTo': cleanEmail,
        },
        if (resolvedSentAt != null)
          'receiptSentAt': Timestamp.fromDate(resolvedSentAt),
        'receiptEmailStatus': receiptEmailStatus,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {
      // Local fallback already updated
    }
  }

  /// Updates the live rider GPS coordinates for an active delivery order.
  Future<void> updateRiderLocation(String id, double lat, double lng) async {
    await _ensureFallbackLoaded();
    final col = _ordersCol;
    if (col != null) {
      try {
        await col.doc(id).update({
          'riderLat': lat,
          'riderLng': lng,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        _rethrowFirestoreError(e, 'updating rider GPS');
      }
    }

    final local = _fallbackOrders[id];
    if (local != null) {
      _fallbackOrders[id] = local.copyWith(
        riderLat: lat,
        riderLng: lng,
        updatedAt: DateTime.now(),
      );
      _notifyFallback();
      if (col == null) {
        _unsyncedOrderIds.add(id);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(id);
      }
    }
  }

  /// O2: Track one order (live stream combining Firestore & local fallback)
  Stream<Order?> watchOrder(String id) {
    if (id.isEmpty) return Stream.value(null);

    return Stream<Order?>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      Order? latestFirestore;
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final local = _fallbackOrders[id];
        final resolved = (local != null &&
                (latestFirestore == null || _unsyncedOrderIds.contains(id)))
            ? local
            : (latestFirestore ?? local);
        if (hasFirestoreEmitted || resolved != null) {
          controller.add(resolved);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        fsSub = col.doc(id).snapshots().listen(
          (doc) {
            hasFirestoreEmitted = true;
            latestFirestore = doc.exists ? Order.fromFirestore(doc) : null;
            emit();
          },
          onError: (_) {
            hasFirestoreEmitted = true;
            emit();
          },
        );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// O2 (Future): Get order once
  Future<Order> getOrder(String id) async {
    await _ensureFallbackLoaded();
    final local = _fallbackOrders[id];
    if (local != null && (_ordersCol == null || _unsyncedOrderIds.contains(id))) {
      return local;
    }

    final col = _ordersCol;
    if (col == null) {
      if (local != null) return local;
      throw NotFoundFailure('Order not found: $id');
    }
    try {
      final doc = await col.doc(id).get();
      if (!doc.exists) {
        if (local != null) return local;
        throw NotFoundFailure('Order not found: $id');
      }
      return Order.fromFirestore(doc);
    } catch (_) {
      final fallback = _fallbackOrders[id];
      if (fallback != null) return fallback;
      throw NotFoundFailure('Order not found: $id');
    }
  }

  /// O3: Customer's active orders (live stream: received, preparing, ready)
  Stream<List<Order>> watchMyActiveOrders(String uid) {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) return Stream.value(const []);

    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> latestFirestore = const [];
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final merged = _mergeOrders(latestFirestore)
            .where((o) =>
                o.userId == cleanUid &&
                (o.status == OrderStatus.received ||
                    o.status == OrderStatus.preparing ||
                    o.status == OrderStatus.ready ||
                    o.status == OrderStatus.outForDelivery))
            .toList()
          ..sort(_compareNewestFirst);
        if (hasFirestoreEmitted || merged.isNotEmpty) {
          controller.add(merged);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        // Single-field query (no composite index required); filter active statuses in Dart.
        fsSub = col.where('userId', isEqualTo: cleanUid).snapshots().listen(
          (snap) {
            hasFirestoreEmitted = true;
            latestFirestore = snap.docs.map(Order.fromFirestore).toList();
            emit();
          },
          onError: (_) {
            hasFirestoreEmitted = true;
            emit();
          },
        );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// O4: Customer's order history (live stream: completed, cancelled)
  Stream<List<Order>> watchHistory(String uid, {int limit = 20}) {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) return Stream.value(const []);

    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> latestFirestore = const [];
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final merged = _mergeOrders(latestFirestore)
            .where((o) =>
                o.userId == cleanUid &&
                (o.status == OrderStatus.completed ||
                    o.status == OrderStatus.cancelled))
            .toList()
          ..sort(_compareNewestFirst);
        if (hasFirestoreEmitted || merged.isNotEmpty) {
          controller.add(
            merged.length > limit ? merged.sublist(0, limit) : merged,
          );
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        // Single-field query (no composite index required); filter history statuses in Dart.
        fsSub = col.where('userId', isEqualTo: cleanUid).snapshots().listen(
          (snap) {
            hasFirestoreEmitted = true;
            latestFirestore = snap.docs.map(Order.fromFirestore).toList();
            emit();
          },
          onError: (_) {
            hasFirestoreEmitted = true;
            emit();
          },
        );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// O4 (Future): Customer's order history paginated
  Future<List<Order>> getOrderHistory(
    String uid, {
    int limit = 20,
    DocumentSnapshot? startAfter,
  }) async {
    final cleanUid = uid.trim();
    if (cleanUid.isEmpty) return const [];

    await _ensureFallbackLoaded();
    final col = _ordersCol;
    if (col == null) {
      final local = _fallbackOrders.values
          .where((o) => o.userId == cleanUid)
          .toList()
        ..sort(_compareNewestFirst);
      return local.length > limit ? local.sublist(0, limit) : local;
    }

    try {
      Query<Map<String, dynamic>> query = col
          .where('userId', isEqualTo: cleanUid)
          .orderBy('createdAt', descending: true)
          .limit(limit);

      if (startAfter != null) {
        query = query.startAfterDocument(startAfter);
      }

      final snapshot = await query.get();
      final list = snapshot.docs.map(Order.fromFirestore).toList();
      final merged = _mergeOrders(list)
          .where((o) => o.userId == cleanUid)
          .toList()
        ..sort(_compareNewestFirst);
      return merged.length > limit ? merged.sublist(0, limit) : merged;
    } catch (_) {
      // Fallback to single-field query without composite index
      try {
        final snapshot = await col.where('userId', isEqualTo: cleanUid).get();
        final list = snapshot.docs.map(Order.fromFirestore).toList();
        final merged = _mergeOrders(list)
            .where((o) => o.userId == cleanUid)
            .toList()
          ..sort(_compareNewestFirst);
        return merged.length > limit ? merged.sublist(0, limit) : merged;
      } catch (e) {
        final local = _fallbackOrders.values
            .where((o) => o.userId == cleanUid)
            .toList()
          ..sort(_compareNewestFirst);
        if (local.isNotEmpty) {
          return local.length > limit ? local.sublist(0, limit) : local;
        }
        throw ValidationFailure('Failed to fetch order history: $e');
      }
    }
  }

  /// O5: Reorder: read past order, verify item availability, restore to cart
  Future<List<String>> reorder({
    required String orderId,
    required CartRepository cart,
    required MenuRepository menu,
  }) async {
    final order = await getOrder(orderId);
    final unavailableItems = <String>[];

    for (final orderItem in order.items) {
      try {
        final menuItem = await menu.getItem(orderItem.itemId);
        if (!menuItem.isAvailable || menuItem.isHidden) {
          unavailableItems.add(menuItem.name);
          continue;
        }

        final custMap = orderItem.customizations;
        final customizations = CartCustomizations.fromMap(custMap);

        await cart.addLine(
          menuItem,
          customizations,
          orderItem.qty,
          note: orderItem.note,
        );
      } catch (_) {
        unavailableItems.add(orderItem.name);
      }
    }

    return unavailableItems;
  }

  /// Adjusts user stamp balance in Firestore safely (no-op if profile doc does not exist).
  Future<void> _adjustFirestoreUserStamps(String uid, int delta) async {
    final fs = firestore;
    if (fs == null || uid.isEmpty || delta == 0 || uid.startsWith('preview-')) {
      return;
    }
    try {
      final userRef = fs.collection('users').doc(uid);
      await fs.runTransaction<void>((tx) async {
        final snap = await tx.get(userRef);
        if (!snap.exists) return;
        final current = (snap.data()?['stamps'] as num?)?.toInt() ?? 0;
        final next = (current + delta).clamp(0, 1 << 30);
        tx.update(userRef, {'stamps': next});
      });
    } catch (_) {
      // Safe fallback when user document does not exist or rules forbid non-owner write
    }
  }

  Future<void> _clearDriverCurrentDelivery(String driverId) async {
    final fs = firestore;
    if (fs == null || driverId.isEmpty || driverId == 'driver_demo') return;
    try {
      await fs.collection('users').doc(driverId).update({
        'currentDeliveryId': null,
        'isAvailable': true,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (_) {}
  }

  Future<CancelOrderResult> _cancelOrderInternal(
    String id, {
    required bool allowPreparing,
    bool allowReady = false,
    String? cancelledBy,
    String? cancelledByRole,
    String? cancelReason,
    bool requireReason = false,
    bool simulateRefundFailure = false,
    OnlineRefundExecutor? executeOnlineRefund,
  }) async {
    final cleanReason = (cancelReason ?? '').trim();
    if (requireReason && cleanReason.isEmpty) {
      throw const ValidationFailure(
        'Please provide a reason before cancelling this order.',
      );
    }
    final effectiveReason =
        cleanReason.isNotEmpty ? cleanReason : 'Cancelled via CafeGO';

    await _ensureFallbackLoaded();
    final col = _ordersCol;
    final local = _fallbackOrders[id];
    final now = DateTime.now();

    Order? cancelledSnapshot;
    bool hadEarnedStamp = false;
    bool hadRedeemedReward = false;
    String orderUserId = '';
    String? priorDriverId;
    bool refundProcessed = false;
    bool refundFailed = false;
    double? refundAmount;

    if (col != null) {
      final docRef = col.doc(id);
      try {
        final doc = await docRef.get();
        if (!doc.exists) {
          throw NotFoundFailure('Order not found: $id');
        }
        final existing = Order.fromFirestore(doc);
        final allowed = existing.status == OrderStatus.received ||
            (allowPreparing && existing.status == OrderStatus.preparing) ||
            (allowReady && existing.status == OrderStatus.ready);
        if (!allowed) {
          final allowedLabel = allowReady
              ? '"received", "preparing", or "ready"'
              : (allowPreparing ? '"received" or "preparing"' : '"received"');
          throw OrderStateFailure(
            'Cannot cancel order in "${existing.status.name}" status. Cancellation is only allowed when $allowedLabel.',
          );
        }

        hadEarnedStamp = existing.stampEarned;
        hadRedeemedReward = existing.discount > 0 ||
            (existing.rewardCode != null && existing.rewardCode!.isNotEmpty);
        orderUserId = existing.userId;
        if ((existing.driverId ?? '').trim().isNotEmpty) {
          priorDriverId = existing.driverId!.trim();
        }

        final resolvedCancelledBy = (cancelledBy ?? '').trim().isNotEmpty
            ? cancelledBy!.trim()
            : (allowPreparing ? 'staff' : existing.userId);
        final resolvedRole = (cancelledByRole ?? '').trim().isNotEmpty
            ? cancelledByRole!.trim()
            : (allowPreparing ? 'staff' : 'customer');

        final updatePayload = <String, dynamic>{
          'status': OrderStatus.cancelled.value,
          'tableReleased': true,
          'deliveryPoolOpen': false,
          if (priorDriverId != null) ...{
            'driverId': null,
            'driverStatus': 'cancelled',
          },
          'cancelledAt': Timestamp.fromDate(now),
          'cancelledBy': resolvedCancelledBy,
          'cancelledByRole': resolvedRole,
          'cancelReason': effectiveReason,
          if (existing.stampEarned) 'stampEarned': false,
          'updatedAt': FieldValue.serverTimestamp(),
        };

        var nextPaymentStatus = existing.paymentStatus;
        var nextRefundStatus = existing.refundStatus;
        DateTime? nextRefundedAt = existing.refundedAt;
        String? nextRefundId = existing.refundId;
        String? nextRefundFailure = existing.refundFailureReason;

        if (existing.isEligibleForRefund) {
          refundAmount = existing.total;
          bool didFail = simulateRefundFailure;
          String? resolvedRefundId;
          String? resolvedFailReason = 'Sandbox refund failed. Retry from Admin.';
          if (!simulateRefundFailure && executeOnlineRefund != null) {
            final res = await executeOnlineRefund(existing);
            didFail = !res.succeeded;
            resolvedRefundId = res.refundId;
            resolvedFailReason = res.failureReason ?? resolvedFailReason;
          }
          if (didFail) {
            refundFailed = true;
            nextRefundStatus = RefundStatus.failed;
            nextRefundFailure = resolvedFailReason;
            updatePayload.addAll({
              'refundStatus': RefundStatus.failed.value,
              'refundAmount': existing.total,
              'refundFailureReason': nextRefundFailure,
            });
          } else {
            refundProcessed = true;
            nextPaymentStatus = PaymentStatus.refunded;
            nextRefundStatus = RefundStatus.refunded;
            nextRefundedAt = now;
            nextRefundId = resolvedRefundId ??
                're_sandbox_${id}_${now.millisecondsSinceEpoch}';
            nextRefundFailure = null;
            updatePayload.addAll({
              'paymentStatus': PaymentStatus.refunded.value,
              'refundStatus': RefundStatus.refunded.value,
              'refundAmount': existing.total,
              'refundedAt': Timestamp.fromDate(now),
              'refundId': nextRefundId,
            });
          }
        }

        await docRef.update(updatePayload);

        cancelledSnapshot = existing.copyWith(
          status: OrderStatus.cancelled,
          stampEarned: false,
          tableReleased: true,
          deliveryPoolOpen: false,
          driverStatus: priorDriverId != null ? 'cancelled' : existing.driverStatus,
          cancelledAt: now,
          cancelledBy: resolvedCancelledBy,
          cancelledByRole: resolvedRole,
          cancelReason: effectiveReason,
          paymentStatus: nextPaymentStatus,
          refundStatus: nextRefundStatus,
          refundAmount: refundAmount ?? existing.refundAmount,
          refundedAt: nextRefundedAt,
          refundId: nextRefundId,
          refundFailureReason: nextRefundFailure,
          updatedAt: now,
        );
      } catch (e) {
        _rethrowFirestoreError(e, 'cancelling order');
      }
    }

    if (local != null) {
      final allowed = local.status == OrderStatus.received ||
          (allowPreparing && local.status == OrderStatus.preparing) ||
          (allowReady && local.status == OrderStatus.ready);
      if (col == null && !allowed) {
        final allowedLabel = allowReady
            ? '"received", "preparing", or "ready"'
            : (allowPreparing ? '"received" or "preparing"' : '"received"');
        throw OrderStateFailure(
          'Cannot cancel order in "${local.status.name}" status. Cancellation is only allowed when $allowedLabel.',
        );
      }
      hadEarnedStamp = hadEarnedStamp || local.stampEarned;
      hadRedeemedReward = hadRedeemedReward ||
          local.discount > 0 ||
          (local.rewardCode ?? '').isNotEmpty;
      if (orderUserId.isEmpty) orderUserId = local.userId;
      if (priorDriverId == null && (local.driverId ?? '').trim().isNotEmpty) {
        priorDriverId = local.driverId!.trim();
      }

      if (col == null && local.isEligibleForRefund) {
        refundAmount = local.total;
        if (simulateRefundFailure) {
          refundFailed = true;
        } else {
          refundProcessed = true;
        }
      }

      final updatedLocal = cancelledSnapshot ??
          local.copyWith(
            status: OrderStatus.cancelled,
            stampEarned: false,
            tableReleased: true,
            deliveryPoolOpen: false,
            cancelledAt: now,
            cancelledBy: (cancelledBy ?? '').trim().isNotEmpty
                ? cancelledBy!.trim()
                : (allowPreparing ? 'staff' : local.userId),
            cancelledByRole: (cancelledByRole ?? '').trim().isNotEmpty
                ? cancelledByRole!.trim()
                : (allowPreparing ? 'staff' : 'customer'),
            cancelReason: effectiveReason,
            paymentStatus: refundProcessed
                ? PaymentStatus.refunded
                : local.paymentStatus,
            refundStatus: refundProcessed
                ? RefundStatus.refunded
                : (refundFailed ? RefundStatus.failed : local.refundStatus),
            refundAmount: refundAmount ?? local.refundAmount,
            refundedAt: refundProcessed ? now : local.refundedAt,
            refundId: refundProcessed
                ? 're_sandbox_${id}_${now.millisecondsSinceEpoch}'
                : local.refundId,
            refundFailureReason:
                refundFailed ? 'Sandbox refund failed. Retry from Admin.' : local.refundFailureReason,
            updatedAt: now,
          );

      _fallbackOrders[id] = updatedLocal;
      cancelledSnapshot ??= updatedLocal;
      _releasedOrderIds.add(id);
      if (col == null) {
        _unsyncedOrderIds.add(id);
        unawaited(_saveFallbackOrdersToPrefs());
      }
      _notifyFallback();
    }

    if (cancelledSnapshot == null) {
      throw NotFoundFailure('Order not found: $id');
    }

    if (priorDriverId != null && priorDriverId.isNotEmpty) {
      await _clearDriverCurrentDelivery(priorDriverId);
    }

    // Retract earned stamp (if any) and refund redeemed 8-stamp reward (if any)
    if (orderUserId.isNotEmpty) {
      if (hadEarnedStamp) {
        await _adjustFirestoreUserStamps(orderUserId, -1);
      }
      if (hadRedeemedReward) {
        await _adjustFirestoreUserStamps(orderUserId, 8);
      }
    }

    return CancelOrderResult(
      order: cancelledSnapshot,
      refundProcessed: refundProcessed,
      refundFailed: refundFailed,
      refundAmount: refundAmount,
      priorDriverId: priorDriverId,
    );
  }

  /// O6: Cancel order (Customer can only cancel while status is 'received')
  Future<void> cancelOrder(String id) async {
    await _cancelOrderInternal(
      id,
      allowPreparing: false,
      allowReady: false,
      cancelledByRole: 'customer',
    );
  }

  /// Staff/Admin cancel order (allowed while 'received', 'preparing', or 'ready')
  Future<void> cancelOrderAsStaff(String id) async {
    await _cancelOrderInternal(
      id,
      allowPreparing: true,
      allowReady: true,
      cancelledByRole: 'staff',
    );
  }

  /// Cancels an order with explicit reason, actor, and atomic refund state.
  Future<CancelOrderResult> cancelOrderWithDetails(
    String id, {
    required bool asStaff,
    required String cancelledBy,
    required String cancelledByRole,
    required String cancelReason,
    bool simulateRefundFailure = false,
    OnlineRefundExecutor? executeOnlineRefund,
  }) async {
    return _cancelOrderInternal(
      id,
      allowPreparing: asStaff,
      allowReady: asStaff,
      cancelledBy: cancelledBy,
      cancelledByRole: cancelledByRole,
      cancelReason: cancelReason,
      requireReason: true,
      simulateRefundFailure: simulateRefundFailure,
      executeOnlineRefund: executeOnlineRefund,
    );
  }

  /// Retries a failed refund for an already-cancelled paid online order.
  /// Never refunds cash/unpaid orders and never double-refunds.
  Future<CancelOrderResult> retryRefund(
    String id, {
    bool simulateFailure = false,
    OnlineRefundExecutor? executeOnlineRefund,
  }) async {
    await _ensureFallbackLoaded();
    final col = _ordersCol;
    final now = DateTime.now();

    Future<CancelOrderResult> applyLocalOrSnapshot(Order order) async {
      if (order.status != OrderStatus.cancelled) {
        throw const OrderStateFailure(
          'Only cancelled orders can be refunded.',
        );
      }
      if (!order.payment.isOnlinePayment ||
          order.paymentStatus == PaymentStatus.unpaid ||
          order.paymentStatus == PaymentStatus.pending) {
        throw const OrderStateFailure(
          'Unpaid or cash orders cannot be refunded online.',
        );
      }
      if (order.isRefundCompleted) {
        throw const OrderStateFailure(
          'This order has already been refunded.',
        );
      }

      bool didFail = simulateFailure;
      String? resolvedRefundId;
      String failMsg = 'Sandbox refund retry failed.';
      if (!simulateFailure && executeOnlineRefund != null) {
        final res = await executeOnlineRefund(order);
        didFail = !res.succeeded;
        resolvedRefundId = res.refundId;
        failMsg = res.failureReason ?? failMsg;
      }

      if (col != null) {
        try {
          if (didFail) {
            await col.doc(id).update({
              'refundStatus': RefundStatus.failed.value,
              'refundAmount': order.total,
              'refundFailureReason': failMsg,
              'updatedAt': FieldValue.serverTimestamp(),
            });
            final updated = order.copyWith(
              refundStatus: RefundStatus.failed,
              refundAmount: order.total,
              refundFailureReason: failMsg,
              updatedAt: now,
            );
            return CancelOrderResult(
              order: updated,
              refundFailed: true,
              refundAmount: order.total,
            );
          }

          final refundId = resolvedRefundId ??
              're_sandbox_${id}_${now.millisecondsSinceEpoch}';
          await col.doc(id).update({
            'paymentStatus': PaymentStatus.refunded.value,
            'refundStatus': RefundStatus.refunded.value,
            'refundAmount': order.total,
            'refundedAt': Timestamp.fromDate(now),
            'refundId': refundId,
            'refundFailureReason': null,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          final updated = order.copyWith(
            paymentStatus: PaymentStatus.refunded,
            refundStatus: RefundStatus.refunded,
            refundAmount: order.total,
            refundedAt: now,
            refundId: refundId,
            refundFailureReason: null,
            updatedAt: now,
          );
          if (_fallbackOrders.containsKey(id)) {
            _fallbackOrders[id] = updated;
            _notifyFallback();
          }
          return CancelOrderResult(
            order: updated,
            refundProcessed: true,
            refundAmount: order.total,
          );
        } catch (e) {
          _rethrowFirestoreError(e, 'retrying refund');
        }
      }

      final updated = simulateFailure
          ? order.copyWith(
              refundStatus: RefundStatus.failed,
              refundAmount: order.total,
              refundFailureReason: 'Sandbox refund retry failed.',
              updatedAt: now,
            )
          : order.copyWith(
              paymentStatus: PaymentStatus.refunded,
              refundStatus: RefundStatus.refunded,
              refundAmount: order.total,
              refundedAt: now,
              refundId: 're_sandbox_${id}_${now.millisecondsSinceEpoch}',
              refundFailureReason: null,
              updatedAt: now,
            );
      _fallbackOrders[id] = updated;
      _notifyFallback();
      unawaited(_saveFallbackOrdersToPrefs());
      return CancelOrderResult(
        order: updated,
        refundProcessed: !simulateFailure,
        refundFailed: simulateFailure,
        refundAmount: order.total,
      );
    }

    if (col != null) {
      final snap = await col.doc(id).get();
      if (!snap.exists) {
        throw NotFoundFailure('Order not found: $id');
      }
      return applyLocalOrSnapshot(Order.fromFirestore(snap));
    }

    final local = _fallbackOrders[id];
    if (local == null) throw NotFoundFailure('Order not found: $id');
    return applyLocalOrSnapshot(local);
  }

  /// Removes an abandoned unpaid draft order (e.g. customer cancelled Stripe sheet)
  /// so it does not clutter order history, and refunds any redeemed stamps.
  Future<void> deleteUnpaidOrder(String id) async {
    await _ensureFallbackLoaded();
    bool hadRedeemedReward = false;
    String orderUserId = '';

    final local = _fallbackOrders[id];
    if (local != null) {
      if (local.paymentStatus == PaymentStatus.paid) return;
      hadRedeemedReward =
          local.discount > 0 || (local.rewardCode ?? '').isNotEmpty;
      orderUserId = local.userId;
      _fallbackOrders.remove(id);
      _unsyncedOrderIds.remove(id);
      _notifyFallback();
      if (_ordersCol == null) {
        unawaited(_saveFallbackOrdersToPrefs());
      }
    }

    final col = _ordersCol;
    if (col != null) {
      final docRef = col.doc(id);
      try {
        final doc = await docRef.get();
        if (doc.exists) {
          final data = doc.data() ?? {};
          final status = OrderStatus.fromString(
            (data['status'] as String?) ?? 'received',
          );
          final pStatus = PaymentStatus.fromString(
            (data['paymentStatus'] as String?) ?? 'unpaid',
          );
          if (status == OrderStatus.received && pStatus != PaymentStatus.paid) {
            final disc = (data['discount'] as num?)?.toDouble() ?? 0.0;
            final rCode = data['rewardCode'] as String?;
            hadRedeemedReward =
                hadRedeemedReward || disc > 0 || (rCode != null && rCode.isNotEmpty);
            if (orderUserId.isEmpty) {
              orderUserId = data['userId'] as String? ?? '';
            }
            await docRef.delete();
          }
        }
      } catch (_) {
        // Ignore if already deleted or offline
      }
    }

    if (orderUserId.isNotEmpty && hadRedeemedReward) {
      await _adjustFirestoreUserStamps(orderUserId, 8);
    }
  }

  /// O7: Live queue for admin/barista (live stream: received, preparing, ready)
  Stream<List<Order>> liveQueue() {
    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> latestFirestore = const [];
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final combined = _mergeOrders(latestFirestore)
            .where((o) =>
                o.status == OrderStatus.received ||
                o.status == OrderStatus.preparing ||
                o.status == OrderStatus.ready ||
                o.status == OrderStatus.outForDelivery)
            .toList()
          ..sort((a, b) => (a.createdAt ?? DateTime(0))
              .compareTo(b.createdAt ?? DateTime(0)));
        if (hasFirestoreEmitted || combined.isNotEmpty) {
          controller.add(combined);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        fsSub = col
            .where('status', whereIn: [
              'received',
              'preparing',
              'ready',
              'out_for_delivery',
            ])
            .snapshots()
            .listen(
              (s) {
                hasFirestoreEmitted = true;
                latestFirestore = s.docs.map(Order.fromFirestore).toList();
                emit();
              },
              onError: (_) {
                hasFirestoreEmitted = true;
                emit();
              },
            );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// Stream of cancelled orders across all types (for Staff/Admin Cancelled tab).
  Stream<List<Order>> watchCancelledOrders() {
    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> latestFirestore = const [];
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final combined = _mergeOrders(latestFirestore)
            .where((o) => o.status == OrderStatus.cancelled)
            .toList()
          ..sort(_compareNewestFirst);
        if (hasFirestoreEmitted || combined.isNotEmpty) {
          controller.add(combined);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        fsSub = col
            .where('status', isEqualTo: OrderStatus.cancelled.value)
            .snapshots()
            .listen(
              (s) {
                hasFirestoreEmitted = true;
                latestFirestore = s.docs.map(Order.fromFirestore).toList();
                emit();
              },
              onError: (_) {
                hasFirestoreEmitted = true;
                emit();
              },
            );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  static bool isTransitionValid(
    OrderStatus current,
    OrderStatus next,
    OrderType type,
  ) {
    return switch (current) {
      OrderStatus.received =>
        next == OrderStatus.preparing || next == OrderStatus.cancelled,
      OrderStatus.preparing => next == OrderStatus.ready,
      OrderStatus.ready => type == OrderType.delivery
          ? next == OrderStatus.outForDelivery
          : next == OrderStatus.completed,
      OrderStatus.outForDelivery =>
        type == OrderType.delivery && next == OrderStatus.completed,
      OrderStatus.completed => false,
      OrderStatus.cancelled => false,
    };
  }

  /// O8: Advance order status with strict workflow & payment validation.
  ///
  /// - Blocks transitioning from `received` to `preparing` while unpaid,
  ///   except Cash-on-Delivery (COD) orders which are paid at the door.
  /// - Delivery enforces `ready -> out_for_delivery -> completed`.
  /// - When `byDriver` is true, writes only driver-whitelisted fields so
  ///   least-privilege `firestore.rules` allow driver completion cleanly.
  Future<void> advanceStatus(
    String id,
    OrderStatus next, {
    bool byDriver = false,
  }) async {
    await _ensureFallbackLoaded();
    final local = _fallbackOrders[id];
    final col = _ordersCol;
    bool awardedStamp = false;
    String orderUserId = '';
    OrderType effectiveType = local?.type ?? OrderType.pickup;

    if (col != null) {
      final docRef = col.doc(id);
      try {
        final doc = await docRef.get();
        if (!doc.exists) {
          if (local == null) {
            throw NotFoundFailure('Order not found: $id');
          }
        } else {
          final data = doc.data() ?? {};
          final currentStatus = OrderStatus.fromString(
            (data['status'] as String?) ?? 'received',
          );
          if (currentStatus == next) {
            if (local != null && local.status != next) {
              _fallbackOrders[id] = local.copyWith(
                status: next,
                updatedAt: DateTime.now(),
              );
              _unsyncedOrderIds.remove(id);
              _notifyFallback();
            }
            return;
          }

          effectiveType = OrderType.fromString(
            (data['type'] as String?) ?? 'pickup',
          );
          final currentPayment = PaymentMethod.fromString(
            (data['payment'] as String?) ?? 'counter',
          );
          final currentPaymentStatus = PaymentStatus.fromString(
            (data['paymentStatus'] as String?) ?? 'unpaid',
          );

          if (!isTransitionValid(currentStatus, next, effectiveType)) {
            throw OrderStateFailure(
              'Invalid transition from "${currentStatus.value}" to "${next.value}"',
            );
          }

          final requiresPrepay = !(effectiveType == OrderType.delivery &&
              currentPayment == PaymentMethod.cash);
          if (currentStatus == OrderStatus.received &&
              next == OrderStatus.preparing &&
              requiresPrepay &&
              currentPaymentStatus != PaymentStatus.paid) {
            throw const OrderStateFailure(
              'Cannot start preparing an unpaid order. Please confirm payment first.',
            );
          }

          final previouslyEarned = data['stampEarned'] as bool? ?? false;
          if (next == OrderStatus.completed && !byDriver && !previouslyEarned) {
            awardedStamp = true;
            orderUserId = (data['userId'] as String?) ?? local?.userId ?? '';
          }

          final shouldMarkCodPaidByDriver = byDriver &&
              next == OrderStatus.completed &&
              currentPayment == PaymentMethod.cash &&
              currentPaymentStatus != PaymentStatus.paid;
          final existingDriverId = (data['driverId'] as String? ?? '').trim();
          final shouldOpenPool = next == OrderStatus.ready &&
              effectiveType == OrderType.delivery &&
              existingDriverId.isEmpty;

          await docRef.update({
            'status': next.value,
            'deliveryPoolOpen': shouldOpenPool,
            if (next == OrderStatus.outForDelivery)
              'driverStatus': 'out_for_delivery',
            if (next == OrderStatus.completed) ...{
              if (byDriver) ...{
                'driverStatus': 'delivered',
                if (shouldMarkCodPaidByDriver) ...{
                  'paymentStatus': PaymentStatus.paid.value,
                  'paidAt': FieldValue.serverTimestamp(),
                },
              } else ...{
                'paymentStatus': PaymentStatus.paid.value,
                if (currentPaymentStatus != PaymentStatus.paid)
                  'paidAt': FieldValue.serverTimestamp(),
                if (effectiveType == OrderType.delivery &&
                    existingDriverId.isNotEmpty)
                  'driverStatus': 'delivered',
                'stampEarned': true,
                'tableReleased': true,
              },
            },
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      } catch (e) {
        _rethrowFirestoreError(e, 'advancing order status');
      }
    }

    if (local != null) {
      if (col == null) {
        if (local.status == next) return;
        if (!isTransitionValid(local.status, next, local.type)) {
          throw OrderStateFailure(
            'Invalid transition from "${local.status.value}" to "${next.value}"',
          );
        }
        if (local.status == OrderStatus.received &&
            next == OrderStatus.preparing &&
            local.requiresPrepayment &&
            local.paymentStatus != PaymentStatus.paid) {
          throw const OrderStateFailure(
            'Cannot start preparing an unpaid order. Please confirm payment first.',
          );
        }
      }

      double? nextRiderLat = local.riderLat;
      double? nextRiderLng = local.riderLng;
      if (local.type == OrderType.delivery &&
          local.branchLat != null &&
          local.branchLng != null &&
          local.deliveryLat != null &&
          local.deliveryLng != null) {
        final start = LatLng(local.branchLat!, local.branchLng!);
        final end = LatLng(local.deliveryLat!, local.deliveryLng!);
        if (next == OrderStatus.ready || next == OrderStatus.outForDelivery) {
          final mid = LocationService.interpolateAlongRoute(
            start,
            end,
            next == OrderStatus.outForDelivery ? 0.6 : 0.45,
          );
          nextRiderLat = mid.latitude;
          nextRiderLng = mid.longitude;
        } else if (next == OrderStatus.completed) {
          nextRiderLat = end.latitude;
          nextRiderLng = end.longitude;
        }
      }

      if (col == null && next == OrderStatus.completed && !byDriver && !local.stampEarned) {
        awardedStamp = true;
        orderUserId = local.userId;
      }

      final markPaidNow = next == OrderStatus.completed &&
          (!byDriver || local.payment == PaymentMethod.cash);
      final now = DateTime.now();

      _fallbackOrders[id] = local.copyWith(
        status: next,
        driverStatus: next == OrderStatus.outForDelivery
            ? 'out_for_delivery'
            : (next == OrderStatus.completed &&
                    local.type == OrderType.delivery
                ? 'delivered'
                : local.driverStatus),
        paymentStatus:
            markPaidNow ? PaymentStatus.paid : local.paymentStatus,
        paidAt: markPaidNow ? (local.paidAt ?? now) : local.paidAt,
        stampEarned: (!byDriver && next == OrderStatus.completed)
            ? true
            : local.stampEarned,
        tableReleased: (!byDriver && next == OrderStatus.completed)
            ? true
            : local.tableReleased,
        riderLat: nextRiderLat,
        riderLng: nextRiderLng,
        updatedAt: now,
      );
      if (next == OrderStatus.completed && !byDriver) {
        _releasedOrderIds.add(id);
      }
      if (col == null) {
        _unsyncedOrderIds.add(id);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(id);
      }
      _notifyFallback();
    }

    if (awardedStamp && !byDriver && orderUserId.isNotEmpty) {
      await _adjustFirestoreUserStamps(orderUserId, 1);
    }
  }

  /// Customer-initiated atomic loyalty stamp claim after a Driver completes a delivery.
  Future<bool> claimCompletedOrderStamp(
    String orderId,
    String customerUid,
  ) async {
    if (orderId.isEmpty || customerUid.isEmpty) return false;
    await _ensureFallbackLoaded();
    bool claimed = false;

    final local = _fallbackOrders[orderId];
    if (local != null) {
      if (local.userId == customerUid &&
          local.status == OrderStatus.completed &&
          !local.stampEarned) {
        _fallbackOrders[orderId] = local.copyWith(
          stampEarned: true,
          updatedAt: DateTime.now(),
        );
        _unsyncedOrderIds.add(orderId);
        _notifyFallback();
        if (_ordersCol == null) {
          unawaited(_saveFallbackOrdersToPrefs());
        }
        claimed = true;
      } else {
        return false;
      }
    }

    final col = _ordersCol;
    if (col != null) {
      try {
        final docRef = col.doc(orderId);
        final doc = await docRef.get();
        if (!doc.exists) return claimed;
        final data = doc.data() ?? {};
        final owner = data['userId'] as String? ?? '';
        final status = OrderStatus.fromString(data['status'] as String? ?? '');
        final alreadyEarned = data['stampEarned'] as bool? ?? false;
        if (owner != customerUid ||
            status != OrderStatus.completed ||
            alreadyEarned) {
          return false;
        }
        await docRef.update({
          'stampEarned': true,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        claimed = true;
      } catch (_) {
        return false;
      }
    }

    if (claimed) {
      await _adjustFirestoreUserStamps(customerUid, 1);
    }
    return claimed;
  }

  /// O9: Get completed orders for today (for sales summary calculation)
  Future<List<Order>> getCompletedToday(DateTime startOfDay) async {
    await _ensureFallbackLoaded();
    final col = _ordersCol;
    if (col == null) {
      return _fallbackOrders.values
          .where((o) =>
              o.status == OrderStatus.completed &&
              (o.updatedAt ?? o.createdAt) != null &&
              !(o.updatedAt ?? o.createdAt)!.isBefore(startOfDay))
          .toList();
    }
    try {
      final snapshot = await col
          .where('status', isEqualTo: OrderStatus.completed.name)
          .get();
      final firestoreList = snapshot.docs.map(Order.fromFirestore).toList();
      final merged = _mergeOrders(firestoreList).where((o) {
        if (o.status != OrderStatus.completed) return false;
        final ts = o.createdAt ?? o.updatedAt;
        return ts != null && !ts.isBefore(startOfDay);
      }).toList();
      return merged;
    } catch (_) {
      return _fallbackOrders.values
          .where((o) =>
              o.status == OrderStatus.completed &&
              (o.createdAt ?? o.updatedAt) != null &&
              !(o.createdAt ?? o.updatedAt)!.isBefore(startOfDay))
          .toList();
    }
  }

  /// O10: Stream all orders across every status (received, preparing, ready, completed, cancelled)
  Stream<List<Order>> watchAllOrders() {
    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> latestFirestore = const [];
      bool hasFirestoreEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final merged = _mergeOrders(latestFirestore)..sort(_compareNewestFirst);
        if (hasFirestoreEmitted || merged.isNotEmpty) {
          controller.add(merged);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        fsSub = col.snapshots().listen(
          (s) {
            hasFirestoreEmitted = true;
            latestFirestore = s.docs.map(Order.fromFirestore).toList();
            emit();
          },
          onError: (_) {
            hasFirestoreEmitted = true;
            emit();
          },
        );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// Stream all delivery orders for the single-driver dashboard & tracking metrics.
  Stream<List<Order>> watchDeliveryOrders({String? driverUid}) {
    return Stream<List<Order>>.multi((controller) async {
      await _ensureFallbackLoaded();
      final col = _ordersCol;
      List<Order> deliveryFirestore = const [];
      bool hasFsEmitted = col == null;
      StreamSubscription<Map<String, Order>>? fallbackSub;
      StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? fsSub;

      void emit() {
        if (controller.isClosed) return;
        final merged = _mergeOrders(deliveryFirestore)
            .where((o) => o.type == OrderType.delivery)
            .toList()
          ..sort(_compareNewestFirst);
        if (hasFsEmitted || merged.isNotEmpty) {
          controller.add(merged);
        }
      }

      emit();

      fallbackSub = _fallbackOrdersController.stream.listen((_) => emit());

      if (col != null) {
        fsSub = col
            .where('type', isEqualTo: OrderType.delivery.value)
            .snapshots()
            .listen(
              (s) {
                hasFsEmitted = true;
                deliveryFirestore = s.docs.map(Order.fromFirestore).toList();
                emit();
              },
              onError: (e) {
                debugPrint('[Driver Delivery Stream] $e');
                hasFsEmitted = true;
                emit();
              },
            );
      }

      controller.onCancel = () async {
        await fallbackSub?.cancel();
        await fsSub?.cancel();
      };
    });
  }

  /// O11: Assign driver to order atomically (prevents two drivers claiming the same order)
  Future<void> assignDriver(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    await _ensureFallbackLoaded();
    final local = _fallbackOrders[orderId];
    final fs = firestore;
    final col = _ordersCol;
    if (fs != null && col != null) {
      try {
        final txError = await fs.runTransaction<AppException?>((transaction) async {
          final docRef = col.doc(orderId);
          final snapshot = await transaction.get(docRef);
          if (!snapshot.exists) {
            return NotFoundFailure('Order not found: $orderId');
          }
          final data = snapshot.data() ?? {};
          final existingDriverId = data['driverId'] as String?;
          if (existingDriverId != null &&
              existingDriverId.isNotEmpty &&
              existingDriverId != driverId) {
            return const OrderStateFailure(
              'Order is already assigned to another driver.',
            );
          }

          final currentStatus = OrderStatus.fromString(
            (data['status'] as String?) ?? 'received',
          );
          final shouldMoveOutForDelivery = currentStatus == OrderStatus.ready;

          transaction.update(docRef, {
            'driverId': driverId,
            'driverName': driverName,
            if (driverPhone != null) 'driverPhone': driverPhone,
            'deliveryPoolOpen': false,
            if (shouldMoveOutForDelivery)
              'status': OrderStatus.outForDelivery.value,
            'driverStatus':
                shouldMoveOutForDelivery ? 'out_for_delivery' : 'assigned',
            'updatedAt': FieldValue.serverTimestamp(),
          });
          return null;
        });
        if (txError != null) {
          throw txError;
        }
      } catch (e) {
        debugPrint('[Driver Sync] Failed to update Firestore with assigned driver: $e');
        _rethrowFirestoreError(e, 'assigning driver');
      }
    }

    if (local != null) {
      if (col == null &&
          local.driverId != null &&
          local.driverId!.isNotEmpty &&
          local.driverId != driverId) {
        throw const OrderStateFailure(
          'Order is already assigned to another driver.',
        );
      }
      final shouldMoveOutForDelivery = local.status == OrderStatus.ready;
      _fallbackOrders[orderId] = local.copyWith(
        driverId: driverId,
        driverName: driverName,
        driverPhone: driverPhone,
        status:
            shouldMoveOutForDelivery ? OrderStatus.outForDelivery : local.status,
        driverStatus:
            shouldMoveOutForDelivery ? 'out_for_delivery' : 'assigned',
        updatedAt: DateTime.now(),
      );
      if (col == null) {
        _unsyncedOrderIds.add(orderId);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(orderId);
      }
      _notifyFallback();
    }
  }

  /// Confirms driver pickup and transitions a single-driver delivery order to Out for Delivery.
  Future<void> driverMarkOutForDelivery(
    String orderId, {
    required String driverId,
    required String driverName,
    String? driverPhone,
  }) async {
    await _ensureFallbackLoaded();
    final local = _fallbackOrders[orderId];
    final col = _ordersCol;
    final cleanDriverId = driverId.trim();
    final cleanDriverName =
        driverName.trim().isNotEmpty ? driverName.trim() : 'Delivery Rider';

    if (col != null) {
      try {
        final docRef = col.doc(orderId);
        final snapshot = await docRef.get();
        if (!snapshot.exists) {
          if (local == null) {
            throw NotFoundFailure('Order not found: $orderId');
          }
        } else {
          final data = snapshot.data() ?? {};
          final currentStatus = OrderStatus.fromString(
            (data['status'] as String?) ?? 'received',
          );
          if (currentStatus == OrderStatus.outForDelivery) {
            return;
          }
          if (currentStatus != OrderStatus.ready) {
            throw OrderStateFailure(
              'Order must be Ready before marking Out for Delivery (current: ${currentStatus.value}).',
            );
          }
          final hasRiderGps = data['riderLat'] != null && data['riderLng'] != null;
          final initLat = (data['branchLat'] as num?)?.toDouble() ??
              LocationService.defaultBranch.coordinates.latitude;
          final initLng = (data['branchLng'] as num?)?.toDouble() ??
              LocationService.defaultBranch.coordinates.longitude;

          await docRef.update({
            'driverId': cleanDriverId,
            'driverName': cleanDriverName,
            if (driverPhone != null && driverPhone.trim().isNotEmpty)
              'driverPhone': driverPhone.trim(),
            'deliveryPoolOpen': false,
            'status': OrderStatus.outForDelivery.value,
            'driverStatus': 'out_for_delivery',
            if (!hasRiderGps) ...{
              'riderLat': initLat,
              'riderLng': initLng,
            },
            'updatedAt': FieldValue.serverTimestamp(),
          });
        }
      } catch (e) {
        debugPrint('[Driver Pickup] Failed to mark order Out for Delivery: $e');
        _rethrowFirestoreError(e, 'starting delivery');
      }
    }

    if (local != null) {
      final hasRiderGps = local.riderLat != null && local.riderLng != null;
      _fallbackOrders[orderId] = local.copyWith(
        driverId: cleanDriverId,
        driverName: cleanDriverName,
        driverPhone: driverPhone,
        deliveryPoolOpen: false,
        status: OrderStatus.outForDelivery,
        driverStatus: 'out_for_delivery',
        riderLat: hasRiderGps
            ? local.riderLat
            : (local.branchLat ?? LocationService.defaultBranch.coordinates.latitude),
        riderLng: hasRiderGps
            ? local.riderLng
            : (local.branchLng ?? LocationService.defaultBranch.coordinates.longitude),
        updatedAt: DateTime.now(),
      );
      if (col == null) {
        _unsyncedOrderIds.add(orderId);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(orderId);
      }
      _notifyFallback();
    }
  }

  /// O12: Record cash payment receipt (for cashier / staff)
  Future<void> markPaymentPaid(String orderId, {String? handledBy}) async {
    await _ensureFallbackLoaded();
    final now = DateTime.now();
    final local = _fallbackOrders[orderId];
    final col = _ordersCol;
    if (col != null) {
      try {
        await col.doc(orderId).update({
          'paymentStatus': PaymentStatus.paid.value,
          'paidAt': FieldValue.serverTimestamp(),
          if (handledBy != null) 'paymentHandledBy': handledBy,
          'paymentHandledAt': FieldValue.serverTimestamp(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } catch (e) {
        debugPrint('[Cashier] Failed to update Firestore with paid payment: $e');
        _rethrowFirestoreError(e, 'marking payment paid');
      }
    }

    if (local != null) {
      _fallbackOrders[orderId] = local.copyWith(
        paymentStatus: PaymentStatus.paid,
        paidAt: local.paidAt ?? now,
        updatedAt: now,
      );
      if (col == null) {
        _unsyncedOrderIds.add(orderId);
        unawaited(_saveFallbackOrdersToPrefs());
      } else {
        _unsyncedOrderIds.remove(orderId);
      }
      _notifyFallback();
    }
  }
}
