import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/menu_repository.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import '../auth/auth_provider.dart';
import '../menu/menu_provider.dart';

// ─── Production Repository & Service Providers ───────────────────────────────

final locationServiceProvider = Provider<LocationService>((ref) {
  return const LocationService();
});

final orderRepositoryProvider = Provider<OrderRepository>((ref) {
  return OrderRepository();
});

final stripeServiceProvider = Provider<StripeService>((ref) {
  return StripeService();
});

final paymongoServiceProvider = Provider<PayMongoService>((ref) {
  return PayMongoService();
});

final notificationEventRepositoryProvider =
    Provider<NotificationRepository>((ref) {
  final orderFs = ref.watch(orderRepositoryProvider).firestore;
  return NotificationRepository(firestore: orderFs);
});

final receiptEmailServiceProvider = Provider<ReceiptEmailService>((ref) {
  return ReceiptEmailService();
});

// ─── Stream Providers ─────────────────────────────────────────────────────────

/// Stream of active orders for a customer (received, preparing, ready).
final activeOrdersStreamProvider =
    StreamProvider.family<List<Order>, String>((ref, uid) {
  if (uid.isEmpty) return Stream.value(const []);
  return ref.watch(orderRepositoryProvider).watchMyActiveOrders(uid);
});

/// Stream of completed / past orders for a customer.
final orderHistoryStreamProvider =
    StreamProvider.family<List<Order>, String>((ref, uid) {
  if (uid.isEmpty) return Stream.value(const []);
  return ref.watch(orderRepositoryProvider).watchHistory(uid);
});

/// Stream of a single order by ID for live order tracking.
final singleOrderStreamProvider =
    StreamProvider.family<Order?, String>((ref, orderId) {
  return ref.watch(orderRepositoryProvider).watchOrder(orderId);
});

/// Stream of the active queue for baristas/staff.
final liveQueueStreamProvider = StreamProvider<List<Order>>((ref) {
  return ref.watch(orderRepositoryProvider).liveQueue();
});

/// Stream of cancelled orders (for Staff KDS & Admin Cancelled tabs).
final cancelledOrdersStreamProvider = StreamProvider<List<Order>>((ref) {
  return ref.watch(orderRepositoryProvider).watchCancelledOrders();
});

/// Stream of all orders across all statuses (active, completed, cancelled).
final allOrdersStreamProvider = StreamProvider<List<Order>>((ref) {
  return ref.watch(orderRepositoryProvider).watchAllOrders();
});

/// Stream of delivery orders scoped to the signed-in driver (`driverId == uid` + open pool).
final deliveryOrdersStreamProvider = StreamProvider<List<Order>>((ref) {
  final profile = ref.watch(authProvider).profile;
  final driverUid =
      (profile?.role.trim().toLowerCase() == 'driver') ? profile?.uid : null;
  return ref
      .watch(orderRepositoryProvider)
      .watchDeliveryOrders(driverUid: driverUid);
});

// ─── Orders State & Notifier ──────────────────────────────────────────────────

@immutable
class OrdersState {
  const OrdersState({
    this.trackingOrderId,
    this.isPlacingOrder = false,
    this.lastPaymongoSession,
    this.lastStripeIntent,
    this.error,
  });

  final String? trackingOrderId;
  final bool isPlacingOrder;
  final PayMongoCheckoutSession? lastPaymongoSession;
  final StripePaymentIntentResult? lastStripeIntent;
  final String? error;

  OrdersState copyWith({
    String? trackingOrderId,
    bool? isPlacingOrder,
    PayMongoCheckoutSession? lastPaymongoSession,
    StripePaymentIntentResult? lastStripeIntent,
    String? error,
    bool clearTrackingOrderId = false,
    bool clearPaymongoSession = false,
    bool clearStripeIntent = false,
    bool clearError = false,
  }) {
    return OrdersState(
      trackingOrderId: clearTrackingOrderId
          ? null
          : (trackingOrderId ?? this.trackingOrderId),
      isPlacingOrder: isPlacingOrder ?? this.isPlacingOrder,
      lastPaymongoSession: clearPaymongoSession
          ? null
          : (lastPaymongoSession ?? this.lastPaymongoSession),
      lastStripeIntent: clearStripeIntent
          ? null
          : (lastStripeIntent ?? this.lastStripeIntent),
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OrdersState &&
          runtimeType == other.runtimeType &&
          trackingOrderId == other.trackingOrderId &&
          isPlacingOrder == other.isPlacingOrder &&
          lastPaymongoSession == other.lastPaymongoSession &&
          lastStripeIntent == other.lastStripeIntent &&
          error == other.error;

  @override
  int get hashCode => Object.hash(
        trackingOrderId,
        isPlacingOrder,
        lastPaymongoSession,
        lastStripeIntent,
        error,
      );
}

class OrdersNotifier extends StateNotifier<OrdersState> {
  OrdersNotifier(
    this._repo, [
    PayMongoService? paymongo,
    this._ref,
    ReceiptEmailService? receiptEmailService,
    StripeService? stripe,
    this.useSandboxPayMongo = true,
    NotificationRepository? notificationRepo,
    MenuRepository? menuRepo,
  ])  : _paymongo = paymongo ?? PayMongoService(),
        _receiptEmail = receiptEmailService ?? ReceiptEmailService(),
        _stripe = stripe ?? StripeService(),
        _notificationRepo = notificationRepo,
        _menuRepo = menuRepo,
        super(const OrdersState());

  final OrderRepository _repo;
  final PayMongoService _paymongo;
  final Ref? _ref;
  final ReceiptEmailService _receiptEmail;
  final StripeService _stripe;
  final bool useSandboxPayMongo;
  final NotificationRepository? _notificationRepo;
  final MenuRepository? _menuRepo;
  final Set<String> _restoredStockOrderIds = {};

  MenuRepository? get _menus {
    if (_menuRepo != null) return _menuRepo;
    if (_ref != null) {
      return _ref.read(menuRepositoryProvider);
    }
    return null;
  }

  Future<void> _adjustStock(
    List<OrderItem> items, {
    required bool decrement,
    String? orderIdForRestoreGuard,
  }) async {
    if (!decrement && orderIdForRestoreGuard != null) {
      if (_restoredStockOrderIds.contains(orderIdForRestoreGuard)) return;
      _restoredStockOrderIds.add(orderIdForRestoreGuard);
    }
    final menuRepo = _menus;
    if (menuRepo == null || items.isEmpty) return;
    final payload = items
        .map((i) => (itemId: i.itemId, name: i.name, qty: i.qty))
        .toList();
    await menuRepo.adjustStockForItems(payload, decrement: decrement);
  }

  NotificationRepository get _notifications {
    if (_notificationRepo != null) return _notificationRepo;
    if (_ref != null) {
      return _ref.read(notificationEventRepositoryProvider);
    }
    return NotificationRepository();
  }

  Future<void> _emitNotification(
    String orderId,
    String eventType, {
    Order? knownOrder,
    String? actorId,
    String? actorRole,
    String? cancelReason,
    String? failureReason,
    double? refundAmount,
    String? previousDriverId,
  }) async {
    try {
      final order = knownOrder ?? await _repo.getOrder(orderId);
      await _notifications.dispatchOrderEventNotifications(
        order: order,
        eventType: eventType,
        actorId: actorId,
        actorRole: actorRole,
        cancelReason: cancelReason,
        failureReason: failureReason,
        refundAmount: refundAmount,
        previousDriverId: previousDriverId,
      );
    } catch (_) {}
  }

  void selectTrackingOrder(String orderId) {
    state = state.copyWith(trackingOrderId: orderId);
  }

  void clearTrackingOrder() {
    state = state.copyWith(clearTrackingOrderId: true);
  }

  /// Clears active tracking and payment session state on sign-out or user switch.
  void resetSession() {
    state = const OrdersState();
  }

  Future<String> placeOrder(OrderDraft draft) async {
    state = state.copyWith(
      isPlacingOrder: true,
      clearError: true,
      clearPaymongoSession: true,
      clearStripeIntent: true,
    );
    var decrementedStock = false;
    try {
      await _adjustStock(draft.items, decrement: true);
      decrementedStock = true;
      PayMongoCheckoutSession? session;
      StripePaymentIntentResult? stripeIntent;
      OrderDraft effectiveDraft = draft;
      final allocatedOrderId = _repo.allocateOrderId();

      final useStripeGateway = draft.payment.isStripe ||
          (draft.payment == PaymentMethod.card && StripeConfig.isConfigured);

      if (useStripeGateway) {
        stripeIntent = await _stripe.createPaymentIntent(
          orderId: allocatedOrderId,
          draft: draft,
        );
        effectiveDraft = OrderDraft(
          userId: draft.userId,
          userName: draft.userName,
          userEmail: draft.userEmail,
          customerPhone: draft.customerPhone,
          customerBackupPhone: draft.customerBackupPhone,
          items: draft.items,
          type: draft.type,
          tableNo: draft.tableNo,
          address: draft.address,
          payment: draft.payment,
          paymentStatus: PaymentStatus.pending,
          stripePaymentIntentId: stripeIntent.id,
          note: draft.note,
          subtotal: draft.subtotal,
          deliveryFee: draft.deliveryFee,
          discount: draft.discount,
          rewardCode: draft.rewardCode,
          branchId: draft.branchId,
          branchName: draft.branchName,
          branchLat: draft.branchLat,
          branchLng: draft.branchLng,
          deliveryLat: draft.deliveryLat,
          deliveryLng: draft.deliveryLng,
          pickupTime: draft.pickupTime,
          serveware: draft.serveware,
        );
      } else if (draft.payment.isPayMongo) {
        session = await _paymongo.createCheckoutSession(
          orderId: allocatedOrderId,
          draft: draft,
          sandbox: useSandboxPayMongo,
        );
        effectiveDraft = OrderDraft(
          userId: draft.userId,
          userName: draft.userName,
          userEmail: draft.userEmail,
          customerPhone: draft.customerPhone,
          customerBackupPhone: draft.customerBackupPhone,
          items: draft.items,
          type: draft.type,
          tableNo: draft.tableNo,
          address: draft.address,
          payment: draft.payment,
          paymentStatus: PaymentStatus.pending,
          paymongoCheckoutId: session.id,
          paymongoCheckoutUrl: session.checkoutUrl,
          note: draft.note,
          subtotal: draft.subtotal,
          deliveryFee: draft.deliveryFee,
          discount: draft.discount,
          rewardCode: draft.rewardCode,
          branchId: draft.branchId,
          branchName: draft.branchName,
          branchLat: draft.branchLat,
          branchLng: draft.branchLng,
          deliveryLat: draft.deliveryLat,
          deliveryLng: draft.deliveryLng,
          pickupTime: draft.pickupTime,
          serveware: draft.serveware,
        );
      }

      final id = await _repo.placeOrder(effectiveDraft, orderId: allocatedOrderId);

      if (stripeIntent != null) {
        await _repo.updatePaymentStatus(
          id,
          PaymentStatus.pending,
          stripePaymentIntentId: stripeIntent.id,
        );
      } else if (session != null) {
        await _repo.updatePaymentStatus(
          id,
          PaymentStatus.pending,
          paymongoCheckoutId: session.id,
          paymongoCheckoutUrl: session.checkoutUrl,
        );
      }

      state = state.copyWith(
        isPlacingOrder: false,
        trackingOrderId: id,
        lastPaymongoSession: session,
        lastStripeIntent: stripeIntent,
      );
      unawaited(
        _emitNotification(
          id,
          NotificationEventType.orderReceived,
          actorId: effectiveDraft.userId,
          actorRole: 'customer',
        ),
      );
      return id;
    } catch (e) {
      if (decrementedStock) {
        try {
          await _adjustStock(draft.items, decrement: false);
        } catch (_) {}
      }
      state = state.copyWith(isPlacingOrder: false, error: e.toString());
      rethrow;
    }
  }

  Future<void> _autoSendReceiptForOrder(
    String orderId, {
    OrderDraft? fallbackDraft,
  }) async {
    Order? order;
    try {
      order = await _repo.getOrder(orderId);
    } catch (_) {}

    if (order == null && fallbackDraft != null) {
      order = Order(
        id: orderId,
        userId: fallbackDraft.userId,
        userName: fallbackDraft.userName,
        userEmail: fallbackDraft.userEmail,
        items: fallbackDraft.items,
        subtotal: fallbackDraft.subtotal,
        deliveryFee: fallbackDraft.deliveryFee,
        discount: fallbackDraft.discount,
        rewardCode: fallbackDraft.rewardCode,
        total: fallbackDraft.total,
        type: fallbackDraft.type,
        tableNo: fallbackDraft.tableNo,
        address: fallbackDraft.address,
        payment: fallbackDraft.payment,
        paymentStatus: fallbackDraft.paymentStatus,
        status: OrderStatus.received,
        note: fallbackDraft.note,
        paymongoCheckoutId: fallbackDraft.paymongoCheckoutId,
        paymongoCheckoutUrl: fallbackDraft.paymongoCheckoutUrl,
        paymongoPaymentId: fallbackDraft.paymongoPaymentId,
        stripePaymentIntentId: fallbackDraft.stripePaymentIntentId,
        stripePaymentId: fallbackDraft.stripePaymentId,
        stripePaymentMethodId: fallbackDraft.stripePaymentMethodId,
        stripePaymentFailureReason: fallbackDraft.stripePaymentFailureReason,
        paidAt: fallbackDraft.paidAt,
        branchId: fallbackDraft.branchId,
        branchName: fallbackDraft.branchName,
        pickupTime: fallbackDraft.pickupTime,
        serveware: fallbackDraft.serveware,
        createdAt: DateTime.now(),
      );
    }

    if (order != null &&
        order.paymentStatus == PaymentStatus.paid &&
        (order.userEmail ?? '').trim().contains('@')) {
      final res = await _receiptEmail.sendOrderReceipt(order);
      if (res.sent) {
        await _repo.updateReceiptEmailStatus(
          order.id,
          receiptSentTo: res.recipientEmail,
          receiptSentAt: DateTime.now(),
          receiptEmailStatus: 'sent',
        );
      }
    }
  }

  /// Deletes an abandoned unpaid online draft so unpaid orders do not linger
  /// in Order History and the customer can modify their cart in Checkout.
  Future<void> cancelAbandonedOnlineOrder(
    String orderId, {
    String? paymentIntentId,
  }) async {
    Order? existing;
    if (_ref != null) {
      try {
        existing = await _repo.getOrder(orderId);
      } catch (_) {}
    }

    if (paymentIntentId != null && paymentIntentId.isNotEmpty) {
      try {
        await _stripe.cancelPaymentIntent(paymentIntentId);
      } catch (_) {}
    }
    try {
      await _repo.deleteUnpaidOrder(orderId);
      if (existing != null) {
        try {
          await _adjustStock(
            existing.items,
            decrement: false,
            orderIdForRestoreGuard: existing.id,
          );
        } catch (_) {}
      }
      if (existing != null &&
          _ref != null &&
          (existing.discount > 0 || (existing.rewardCode ?? '').isNotEmpty)) {
        await _ref.read(authProvider.notifier).syncOrderStampDelta(
              8,
              targetUserId: existing.userId,
            );
      }
    } catch (_) {}
    state = state.copyWith(
      clearTrackingOrderId: true,
      clearStripeIntent: true,
      clearPaymongoSession: true,
    );
  }

  Future<void> cancelAbandonedStripeOrder(
    String orderId, {
    String? paymentIntentId,
  }) =>
      cancelAbandonedOnlineOrder(orderId, paymentIntentId: paymentIntentId);

  Future<void> completeStripePayment(
    String orderId, {
    String? paymentIntentId,
    String? paymentId,
    String? paymentMethodId,
  }) async {
    await _repo.updatePaymentStatus(
      orderId,
      PaymentStatus.paid,
      stripePaymentIntentId: paymentIntentId,
      stripePaymentId:
          paymentId ?? 'ch_${DateTime.now().millisecondsSinceEpoch}',
      stripePaymentMethodId: paymentMethodId,
      paidAt: DateTime.now(),
    );
    unawaited(_autoSendReceiptForOrder(orderId));
    unawaited(_emitNotification(orderId, NotificationEventType.paymentPaid));
  }

  Future<void> failStripePayment(
    String orderId, {
    String? reason,
  }) async {
    final failReason = reason ?? 'Payment declined or failed.';
    await _repo.updatePaymentStatus(
      orderId,
      PaymentStatus.failed,
      stripePaymentFailureReason: failReason,
    );
    unawaited(
      _emitNotification(
        orderId,
        NotificationEventType.paymentFailed,
        failureReason: failReason,
      ),
    );
  }

  Future<StripePaymentIntentResult> createOrRefreshStripeIntent(
    Order order,
  ) async {
    final draft = OrderDraft(
      userId: order.userId,
      userName: order.userName,
      userEmail: order.userEmail,
      items: order.items,
      type: order.type,
      tableNo: order.tableNo,
      address: order.address,
      payment: order.payment,
      paymentStatus: order.paymentStatus,
      note: order.note,
      subtotal: order.computedSubtotal,
      deliveryFee: order.deliveryFee,
      discount: order.discount,
      rewardCode: order.rewardCode,
      branchId: order.branchId,
      branchName: order.branchName,
      branchLat: order.branchLat,
      branchLng: order.branchLng,
      deliveryLat: order.deliveryLat,
      deliveryLng: order.deliveryLng,
      pickupTime: order.pickupTime,
      serveware: order.serveware,
    );

    final intent = await _stripe.createPaymentIntent(
      orderId: order.id,
      draft: draft,
    );
    await _repo.updatePaymentStatus(
      order.id,
      PaymentStatus.pending,
      stripePaymentIntentId: intent.id,
    );
    state = state.copyWith(lastStripeIntent: intent);
    return intent;
  }

  Future<PaymentStatus> verifyStripePayment(
    String orderId,
    String paymentIntentId,
  ) async {
    final check = await _stripe.retrievePaymentIntentStatus(paymentIntentId);
    if (check.paymentStatus == PaymentStatus.paid) {
      await _repo.updatePaymentStatus(
        orderId,
        PaymentStatus.paid,
        stripePaymentIntentId: paymentIntentId,
        stripePaymentId: check.paymentId ?? 'ch_${paymentIntentId.replaceFirst('pi_', '')}',
        stripePaymentMethodId: check.paymentMethodId,
        paidAt: DateTime.now(),
      );
      unawaited(_autoSendReceiptForOrder(orderId));
      unawaited(_emitNotification(orderId, NotificationEventType.paymentPaid));
    } else if (check.paymentStatus == PaymentStatus.failed) {
      await _repo.updatePaymentStatus(
        orderId,
        PaymentStatus.failed,
        stripePaymentFailureReason: check.failureReason,
      );
      unawaited(
        _emitNotification(
          orderId,
          NotificationEventType.paymentFailed,
          failureReason: check.failureReason,
        ),
      );
    }
    return check.paymentStatus;
  }

  Future<void> completePayMongoPayment(
    String orderId, {
    String? paymentId,
  }) async {
    await _repo.updatePaymentStatus(
      orderId,
      PaymentStatus.paid,
      paymongoPaymentId:
          paymentId ?? 'pay_${DateTime.now().millisecondsSinceEpoch}',
      paidAt: DateTime.now(),
    );
    unawaited(_autoSendReceiptForOrder(orderId));
    unawaited(_emitNotification(orderId, NotificationEventType.paymentPaid));
  }

  Future<PayMongoCheckoutSession> createOrRefreshPayMongoSession(
    Order order,
  ) async {
    final draft = OrderDraft(
      userId: order.userId,
      userName: order.userName,
      userEmail: order.userEmail,
      items: order.items,
      type: order.type,
      tableNo: order.tableNo,
      address: order.address,
      payment: order.payment,
      paymentStatus: order.paymentStatus,
      note: order.note,
      subtotal: order.computedSubtotal,
      deliveryFee: order.deliveryFee,
      discount: order.discount,
      rewardCode: order.rewardCode,
      branchId: order.branchId,
      branchName: order.branchName,
      branchLat: order.branchLat,
      branchLng: order.branchLng,
      deliveryLat: order.deliveryLat,
      deliveryLng: order.deliveryLng,
      pickupTime: order.pickupTime,
      serveware: order.serveware,
    );

    final session = await _paymongo.createCheckoutSession(
      orderId: order.id,
      draft: draft,
      sandbox: useSandboxPayMongo,
    );
    await _repo.updatePaymentStatus(
      order.id,
      PaymentStatus.pending,
      paymongoCheckoutId: session.id,
      paymongoCheckoutUrl: session.checkoutUrl,
    );
    state = state.copyWith(lastPaymongoSession: session);
    return session;
  }

  Future<PaymentStatus> verifyPayMongoPayment(
    String orderId,
    String checkoutSessionId,
  ) async {
    final status =
        await _paymongo.retrieveCheckoutSessionStatus(checkoutSessionId);
    if (status == PaymentStatus.paid) {
      await _repo.updatePaymentStatus(
        orderId,
        PaymentStatus.paid,
        paymongoPaymentId: 'pm_${checkoutSessionId.replaceAll('cs_', '')}',
      );
      unawaited(_autoSendReceiptForOrder(orderId));
    } else if (status == PaymentStatus.failed) {
      await _repo.updatePaymentStatus(orderId, PaymentStatus.failed);
    }
    return status;
  }

  Future<ReceiptEmailResult> sendOrderReceiptEmail(
    Order order, {
    String? recipientEmail,
    bool openMailClient = false,
  }) async {
    final trimmed = recipientEmail?.trim();
    final res = await _receiptEmail.sendOrderReceipt(
      order,
      overrideEmail: trimmed,
      openMailClientFallback: openMailClient,
    );
    if (res.sent) {
      await _repo.updateReceiptEmailStatus(
        order.id,
        receiptSentTo: res.recipientEmail,
        receiptSentAt: DateTime.now(),
        receiptEmailStatus: 'sent',
      );
    }
    return res;
  }

  Future<void> advanceStatus(
    String orderId,
    OrderStatus next, {
    bool byDriver = false,
  }) async {
    Order? existing;
    try {
      existing = await _repo.getOrder(orderId);
    } catch (_) {}

    if (existing != null && existing.status == next) {
      return;
    }

    await _repo.advanceStatus(orderId, next, byDriver: byDriver);

    if (next == OrderStatus.completed &&
        !byDriver &&
        existing != null &&
        !existing.stampEarned &&
        _ref != null) {
      await _ref.read(authProvider.notifier).syncOrderStampDelta(
            1,
            targetUserId: existing.userId,
          );
    }

    if (next == OrderStatus.completed &&
        existing != null &&
        !existing.isReceiptEmailed &&
        (existing.userEmail ?? '').trim().contains('@')) {
      unawaited(_autoSendReceiptForOrder(orderId));
    }

    final actor = _ref?.read(authProvider).profile;
    final eventType = switch (next) {
      OrderStatus.preparing => NotificationEventType.orderPreparing,
      OrderStatus.ready => NotificationEventType.orderReady,
      OrderStatus.outForDelivery => NotificationEventType.outForDelivery,
      OrderStatus.completed => NotificationEventType.orderCompleted,
      OrderStatus.cancelled => NotificationEventType.orderCancelled,
      OrderStatus.received => NotificationEventType.orderReceived,
    };
    unawaited(
      _emitNotification(
        orderId,
        eventType,
        actorId: actor?.uid,
        actorRole: byDriver ? 'driver' : (actor?.role ?? 'staff'),
      ),
    );
  }

  Future<void> claimCompletedOrderStamp(Order order) async {
    if (order.status != OrderStatus.completed || order.stampEarned) return;
    final currentUid = _ref?.read(authProvider).profile?.uid ?? '';
    if (currentUid.isEmpty || currentUid != order.userId) return;

    final claimed = await _repo.claimCompletedOrderStamp(order.id, currentUid);
    if (claimed && _ref != null) {
      await _ref.read(authProvider.notifier).syncOrderStampDelta(
            1,
            targetUserId: currentUid,
          );
    }
  }

  /// Staff cashier records cash payment as paid and emails receipt if available.
  Future<void> markPaymentPaid(String orderId, {String? handledBy}) async {
    await _repo.markPaymentPaid(orderId, handledBy: handledBy);
    unawaited(_autoSendReceiptForOrder(orderId));
    unawaited(
      _emitNotification(
        orderId,
        NotificationEventType.paymentPaid,
        actorId: handledBy,
        actorRole: 'staff',
      ),
    );
  }

  Future<CancelOrderResult> cancelOrderWithReason(
    String orderId, {
    required String cancelReason,
    bool asStaff = false,
    String? cancelledBy,
    String? cancelledByRole,
    bool simulateRefundFailure = false,
  }) async {
    final profile = _ref?.read(authProvider).profile;
    final resolvedActorId = (cancelledBy ?? profile?.uid ?? '').trim();
    final resolvedRole = (cancelledByRole ??
            (asStaff ? (profile?.role ?? 'staff') : 'customer'))
        .trim()
        .toLowerCase();

    final result = await _repo.cancelOrderWithDetails(
      orderId,
      asStaff: asStaff,
      cancelledBy: resolvedActorId,
      cancelledByRole: resolvedRole,
      cancelReason: cancelReason,
      simulateRefundFailure: simulateRefundFailure,
      executeOnlineRefund: (order) async {
        final r = await _stripe.createRefund(
          orderId: order.id,
          paymentIntentId: order.stripePaymentIntentId,
          chargeId: order.stripePaymentId,
          amountCentavos: (order.total * 100).round(),
        );
        return (
          succeeded: r.succeeded,
          refundId: r.refundId,
          failureReason: r.failureReason,
        );
      },
    );

    if (_ref != null) {
      final existing = result.order;
      final delta =
          ((existing.discount > 0 || (existing.rewardCode ?? '').isNotEmpty)
              ? 8
              : 0);
      if (delta != 0) {
        await _ref.read(authProvider.notifier).syncOrderStampDelta(
              delta,
              targetUserId: existing.userId,
            );
      }
    }

    try {
      await _adjustStock(
        result.order.items,
        decrement: false,
        orderIdForRestoreGuard: result.order.id,
      );
    } catch (_) {}

    await _emitNotification(
      orderId,
      NotificationEventType.orderCancelled,
      knownOrder: result.order,
      actorId: resolvedActorId,
      actorRole: resolvedRole,
      cancelReason: result.order.cancelReason,
      previousDriverId: result.priorDriverId,
    );

    if (result.refundProcessed) {
      await _emitNotification(
        orderId,
        NotificationEventType.refundRefunded,
        knownOrder: result.order,
        actorId: resolvedActorId,
        actorRole: resolvedRole,
        refundAmount: result.refundAmount,
      );
    } else if (result.refundFailed) {
      await _emitNotification(
        orderId,
        NotificationEventType.refundFailed,
        knownOrder: result.order,
        actorId: resolvedActorId,
        actorRole: resolvedRole,
        refundAmount: result.refundAmount,
        failureReason: result.order.refundFailureReason,
      );
    }

    return result;
  }

  Future<CancelOrderResult> retryRefund(
    String orderId, {
    bool simulateFailure = false,
  }) async {
    final actor = _ref?.read(authProvider).profile;
    final result = await _repo.retryRefund(
      orderId,
      simulateFailure: simulateFailure,
      executeOnlineRefund: (order) async {
        final r = await _stripe.createRefund(
          orderId: order.id,
          paymentIntentId: order.stripePaymentIntentId,
          chargeId: order.stripePaymentId,
          amountCentavos: (order.total * 100).round(),
        );
        return (
          succeeded: r.succeeded,
          refundId: r.refundId,
          failureReason: r.failureReason,
        );
      },
    );
    if (result.refundProcessed) {
      await _emitNotification(
        orderId,
        NotificationEventType.refundRefunded,
        knownOrder: result.order,
        actorId: actor?.uid,
        actorRole: actor?.role ?? 'admin',
        refundAmount: result.refundAmount,
      );
    } else if (result.refundFailed) {
      await _emitNotification(
        orderId,
        NotificationEventType.refundFailed,
        knownOrder: result.order,
        actorId: actor?.uid,
        actorRole: actor?.role ?? 'admin',
        refundAmount: result.refundAmount,
        failureReason: result.order.refundFailureReason,
      );
    }
    return result;
  }

  Future<void> cancelOrder(String orderId) async {
    Order? existing;
    if (_ref != null) {
      try {
        existing = await _repo.getOrder(orderId);
      } catch (_) {}
    }

    await _repo.cancelOrder(orderId);

    if (existing != null && _ref != null) {
      final delta = (existing.stampEarned ? -1 : 0) +
          ((existing.discount > 0 || (existing.rewardCode ?? '').isNotEmpty)
              ? 8
              : 0);
      if (delta != 0) {
        await _ref.read(authProvider.notifier).syncOrderStampDelta(
              delta,
              targetUserId: existing.userId,
            );
      }
    }

    if (existing != null) {
      try {
        await _adjustStock(
          existing.items,
          decrement: false,
          orderIdForRestoreGuard: existing.id,
        );
      } catch (_) {}
    }

    await _emitNotification(
      orderId,
      NotificationEventType.orderCancelled,
      actorRole: 'customer',
    );
  }

  Future<void> updateRiderLocation(
    String orderId,
    double lat,
    double lng,
  ) async {
    await _repo.updateRiderLocation(orderId, lat, lng);
  }
}

final ordersProvider =
    StateNotifierProvider<OrdersNotifier, OrdersState>((ref) {
  final notifier = OrdersNotifier(
    ref.watch(orderRepositoryProvider),
    ref.watch(paymongoServiceProvider),
    ref,
    ref.watch(receiptEmailServiceProvider),
    ref.watch(stripeServiceProvider),
  );
  ref.listen<String?>(
    authProvider.select((s) => s.profile?.uid),
    (previousUid, nextUid) {
      if (previousUid != nextUid) {
        notifier.resetSession();
      }
    },
  );
  return notifier;
});
