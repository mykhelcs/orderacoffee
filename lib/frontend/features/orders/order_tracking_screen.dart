import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/core/url_opener.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/delivery_eta_calculator.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/menu/menu_provider.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/cup_icon.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/cancel_order_dialog.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import 'package:orderacoffee/frontend/widgets/scooter_delivery_graphic.dart';
import 'package:orderacoffee/frontend/widgets/stripe_payment_sheet.dart';
import 'orders_provider.dart';
import 'rating_provider.dart';

class OrderTrackingScreen extends ConsumerStatefulWidget {
  const OrderTrackingScreen({
    super.key,
    required this.orderId,
  });

  final String orderId;

  @override
  ConsumerState<OrderTrackingScreen> createState() => _OrderTrackingScreenState();
}

class _OrderTrackingScreenState extends ConsumerState<OrderTrackingScreen> {
  bool _ratingShown = false;
  bool _stampClaimRequested = false;
  RouteMetrics? _resolvedRoute;
  String? _resolvedRouteKey;
  int _routeRequestSeq = 0;

  static String _buildRouteKey(LatLng origin, LatLng dest) =>
      '${origin.latitude.toStringAsFixed(4)},${origin.longitude.toStringAsFixed(4)}'
      '->${dest.latitude.toStringAsFixed(4)},${dest.longitude.toStringAsFixed(4)}';

  void _maybeResolveRoadRoute(LatLng origin, LatLng dest) {
    final key = _buildRouteKey(origin, dest);
    if (_resolvedRouteKey == key) return;
    _resolvedRouteKey = key;
    final seq = ++_routeRequestSeq;
    unawaited(
      ref.read(locationServiceProvider).fetchRoadRoute(origin, dest).then((m) {
        if (!mounted || seq != _routeRequestSeq) return;
        setState(() {
          _resolvedRoute = m;
        });
      }),
    );
  }

  @override
  void initState() {
    super.initState();
    unawaited(StripeConfig.loadRuntimeKeys());
  }

  void _maybeClaimStamp(Order? order) {
    if (order == null ||
        order.status != OrderStatus.completed ||
        order.stampEarned ||
        _stampClaimRequested) {
      return;
    }
    _stampClaimRequested = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(
          ref.read(ordersProvider.notifier).claimCompletedOrderStamp(order),
        );
      }
    });
  }

  String _formatOrderCode(String id) {
    if (id.isEmpty) return 'Order #BB2456';
    final clean = id.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final suffix = clean.length >= 4
        ? clean.substring(clean.length - 4).toUpperCase()
        : clean.toUpperCase().padLeft(4, '0');
    return 'Order #BB$suffix';
  }

  void _maybeScheduleRatingSheet(Order? order) {
    if (order == null ||
        order.status != OrderStatus.completed ||
        _ratingShown) {
      return;
    }
    _ratingShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _checkAndShowRatingSheet(order);
      }
    });
  }

  Future<void> _checkAndShowRatingSheet(Order order) async {
    final user = ref.read(authProvider).profile;
    if (user == null) return;
    try {
      final hasRated = await ref.read(ratingRepositoryProvider).hasRated(
            orderId: order.id,
            userId: user.uid,
          );
      if (!hasRated && mounted) {
        _showRatingBottomSheet(order, user.uid);
      }
    } catch (_) {}
  }

  void _showRatingBottomSheet(Order order, String userId) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _OrderRatingSheet(order: order, userId: userId),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgCanvas =
        isDark ? const Color(0xFF1E1919) : const Color(0xFFFAF7F2);
    final cardBg = isDark ? AppColors.cardDark : Colors.white;
    final lineCol = isDark ? AppColors.lineDark : const Color(0xFFE8DFD5);
    final inkCol = isDark ? AppColors.inkDark : const Color(0xFF1B120C);
    final muteCol = isDark ? AppColors.muteDark : const Color(0xFF7A6D65);
    final brownAccent =
        isDark ? const Color(0xFFD4A373) : const Color(0xFF3B2314);
    final lightStepBg =
        isDark ? const Color(0xFF2E2425) : const Color(0xFFD9D4CC);

    ref.listen<AsyncValue<Order?>>(
        singleOrderStreamProvider(widget.orderId), (prev, next) {
      final prevStatus = prev?.valueOrNull?.status;
      final nextOrder = next.valueOrNull;
      if (nextOrder?.status == OrderStatus.completed &&
          prevStatus != OrderStatus.completed) {
        ref.read(authProvider.notifier).refreshProfile();
      }
      _maybeClaimStamp(nextOrder);
      _maybeScheduleRatingSheet(nextOrder);
    });

    final orderAsync = ref.watch(singleOrderStreamProvider(widget.orderId));
    _maybeClaimStamp(orderAsync.valueOrNull);
    _maybeScheduleRatingSheet(orderAsync.valueOrNull);
    final menuItems = ref.watch(menuStreamProvider).valueOrNull ?? [];
    final allOrders =
        ref.watch(allOrdersStreamProvider).valueOrNull ?? const <Order>[];

    return Scaffold(
      backgroundColor: bgCanvas,
      body: orderAsync.when(
        loading: () => Center(
          child: CircularProgressIndicator(
            valueColor: AlwaysStoppedAnimation<Color>(brownAccent),
          ),
        ),
        error: (err, stack) => Center(child: Text('Error: $err')),
        data: (order) {
          if (order == null) {
            return Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Order not found',
                    style: GoogleFonts.figtree(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: inkCol,
                    ),
                  ),
                  const SizedBox(height: 12),
                  GhostButton(
                    label: 'View all orders',
                    onPressed: () => context.go('/orders'),
                  ),
                ],
              ),
            );
          }

          int activeStepIndex = 2;
          if (order.status == OrderStatus.received) {
            activeStepIndex = 0;
          } else if (order.status == OrderStatus.preparing) {
            activeStepIndex = 1;
          } else if (order.status == OrderStatus.ready) {
            activeStepIndex = 2;
          } else if (order.status == OrderStatus.outForDelivery) {
            activeStepIndex = order.type == OrderType.delivery ? 3 : 2;
          } else if (order.status == OrderStatus.completed) {
            activeStepIndex = order.type == OrderType.delivery ? 4 : 3;
          } else if (order.status == OrderStatus.cancelled) {
            activeStepIndex = -1;
          }

          final branchCoords =
              (order.branchLat != null && order.branchLng != null)
                  ? LatLng(order.branchLat!, order.branchLng!)
                  : LocationService.defaultBranch.coordinates;

          final customerCoords =
              (order.deliveryLat != null && order.deliveryLng != null)
                  ? LatLng(order.deliveryLat!, order.deliveryLng!)
                  : (order.type == OrderType.delivery
                      ? LocationService.defaultCustomerCoordinates
                      : null);

          final riderCoords = (order.riderLat != null && order.riderLng != null)
              ? LatLng(order.riderLat!, order.riderLng!)
              : ((order.status == OrderStatus.ready ||
                          order.status == OrderStatus.outForDelivery) &&
                      customerCoords != null
                  ? LocationService.interpolateLocation(
                      branchCoords,
                      customerCoords,
                      order.status == OrderStatus.outForDelivery ? 0.65 : 0.45,
                    )
                  : null);

          final isPickup = order.type == OrderType.pickup;

          final etaOrigin = (order.status == OrderStatus.outForDelivery &&
                  riderCoords != null)
              ? riderCoords
              : branchCoords;

          RouteMetrics? effectiveRoute;
          if (order.type == OrderType.delivery && customerCoords != null) {
            final routeKey = _buildRouteKey(etaOrigin, customerCoords);
            if (order.status != OrderStatus.completed &&
                order.status != OrderStatus.cancelled) {
              _maybeResolveRoadRoute(etaOrigin, customerCoords);
            }
            if (_resolvedRoute != null && _resolvedRouteKey == routeKey) {
              effectiveRoute = _resolvedRoute;
            } else {
              effectiveRoute = DeliveryEtaCalculator.estimateRouteFallback(
                etaOrigin,
                customerCoords,
              );
            }
          }

          final activeQueue = DeliveryEtaCalculator.countActiveBranchQueue(
            allOrders,
            branchId: order.branchId,
            excludeOrderId: order.id,
          );
          final etaEstimate = DeliveryEtaCalculator.computeEstimate(
            type: order.type,
            status: order.status,
            itemCount: order.totalItemQuantity,
            activeQueueCount: activeQueue,
            route: effectiveRoute,
            now: DateTime.now(),
          );

          Widget buildOrderContent(
            ScrollController? scrollController, {
            required bool showDragHandle,
          }) {
            return SingleChildScrollView(
              controller: scrollController,
              padding: const EdgeInsets.symmetric(
                horizontal: 20,
                vertical: 12,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showDragHandle)
                    Center(
                      child: Container(
                        width: 44,
                        height: 5,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(
                          color: muteCol.withValues(alpha: 0.3),
                          borderRadius: BorderRadius.circular(99),
                        ),
                      ),
                    ),

                  // Order Number & Payment Status Row
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      Text(
                        _formatOrderCode(order.id),
                        style: GoogleFonts.figtree(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: inkCol,
                        ),
                      ),
                      _PaymentStatusBadge(order: order),
                    ],
                  ),
                  const SizedBox(height: 12),

                        if (order.status == OrderStatus.cancelled) ...[
                          Container(
                            padding: const EdgeInsets.all(14),
                            margin: const EdgeInsets.only(bottom: 12),
                            decoration: BoxDecoration(
                              color: AppColors.bad.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: AppColors.bad.withValues(alpha: 0.4),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.cancel_outlined,
                                  color: AppColors.bad,
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    'This order has been cancelled.',
                                    style: GoogleFonts.figtree(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.bad,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],

                        // Stripe Payment Card (for pending / unpaid / failed Stripe orders)
                        if (order.payment.isStripe &&
                            (order.paymentStatus == PaymentStatus.pending ||
                                order.paymentStatus == PaymentStatus.unpaid ||
                                order.paymentStatus == PaymentStatus.failed) &&
                            order.status != OrderStatus.cancelled) ...[
                          StatefulBuilder(
                            builder: (context, setPayCardState) {
                              var isBusy = false;
                              final intentId = order.stripePaymentIntentId ?? '';
                              final isLiveIntent = StripeConfig.isConfigured &&
                                  intentId.isNotEmpty &&
                                  !intentId.startsWith('pi_test_');
                              final isFailed =
                                  order.paymentStatus == PaymentStatus.failed;

                              Future<void> openStripeSheet() async {
                                setPayCardState(() => isBusy = true);
                                try {
                                  final cached =
                                      ref.read(ordersProvider).lastStripeIntent;
                                  final intent = (cached != null &&
                                          cached.orderId == order.id &&
                                          !cached.isSimulated ==
                                              StripeConfig.isConfigured)
                                      ? cached
                                      : await ref
                                          .read(ordersProvider.notifier)
                                          .createOrRefreshStripeIntent(order);
                                  if (!context.mounted) return;
                                  setPayCardState(() => isBusy = false);
                                  await showStripePaymentSheet(
                                    context: context,
                                    ref: ref,
                                    orderId: order.id,
                                    initialIntent: intent,
                                    amount: order.total,
                                  );
                                } finally {
                                  if (context.mounted) {
                                    setPayCardState(() => isBusy = false);
                                  }
                                }
                              }

                              Future<void> verifyStripeStatus() async {
                                setPayCardState(() => isBusy = true);
                                try {
                                  final status = await ref
                                      .read(ordersProvider.notifier)
                                      .verifyStripePayment(
                                        order.id,
                                        intentId,
                                      );
                                  if (!context.mounted) return;
                                  final message = switch (status) {
                                    PaymentStatus.paid =>
                                      'Payment verified!',
                                    PaymentStatus.failed =>
                                      'Payment was reported as failed or cancelled.',
                                    _ =>
                                      'Payment is still awaiting confirmation.',
                                  };
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(message),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                } finally {
                                  if (context.mounted) {
                                    setPayCardState(() => isBusy = false);
                                  }
                                }
                              }

                              return Container(
                                padding: const EdgeInsets.all(18),
                                margin: const EdgeInsets.only(bottom: 16),
                                decoration: BoxDecoration(
                                  color: cardBg,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: (isFailed
                                            ? AppColors.bad
                                            : AppColors.warn)
                                        .withValues(alpha: 0.45),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: isDark ? 0.2 : 0.05,
                                      ),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Icon(
                                          isFailed
                                              ? Icons.error_outline_rounded
                                              : Icons.credit_card_rounded,
                                          color: isFailed
                                              ? AppColors.bad
                                              : AppColors.warn,
                                          size: 22,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            isFailed
                                                ? 'Card Payment Failed — Retry'
                                                : 'Complete Card Payment',
                                            style: GoogleFonts.figtree(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w700,
                                              color: inkCol,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      (order.stripePaymentFailureReason ?? '')
                                              .isNotEmpty
                                          ? order.stripePaymentFailureReason!
                                          : 'Complete your online payment so baristas can start preparing your order.',
                                      style: GoogleFonts.figtree(
                                        fontSize: 12.5,
                                        color: isFailed
                                            ? AppColors.bad
                                            : muteCol,
                                      ),
                                    ),
                                    if (intentId.isNotEmpty) ...[
                                      const SizedBox(height: 6),
                                      Text(
                                        'Reference: $intentId',
                                        style: GoogleFonts.figtree(
                                          fontSize: 11,
                                          color: muteCol,
                                        ),
                                      ),
                                    ],
                                    const SizedBox(height: 14),
                                    BrandButton(
                                      label: isFailed
                                          ? 'Retry Card Payment'
                                          : 'Pay with Card',
                                      trailing: peso(order.total),
                                      isLoading: isBusy,
                                      onPressed:
                                          isBusy ? null : openStripeSheet,
                                    ),
                                    if (isLiveIntent) ...[
                                      const SizedBox(height: 10),
                                      SizedBox(
                                        width: double.infinity,
                                        child: GhostButton(
                                          label: 'Verify Payment Status',
                                          icon: Icons.verified_rounded,
                                          onPressed: isBusy
                                              ? null
                                              : verifyStripeStatus,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ],

                        // GCash / PayMongo QR Code Card + PayMongo Checkout / PAY Button
                        if (order.payment.isPayMongo &&
                            (order.paymentStatus == PaymentStatus.pending ||
                                order.paymentStatus == PaymentStatus.unpaid) &&
                            order.status != OrderStatus.cancelled) ...[
                          StatefulBuilder(
                            builder: (context, setPayCardState) {
                              var isBusy = false;
                              final checkoutId = order.paymongoCheckoutId ?? '';
                              final isLiveConfigured =
                                  PayMongoConfig.isConfigured;
                              final isLiveSession = isLiveConfigured &&
                                  checkoutId.isNotEmpty &&
                                  !checkoutId.startsWith('cs_test_');
                              final checkoutUrl =
                                  (order.paymongoCheckoutUrl != null &&
                                          order.paymongoCheckoutUrl!.isNotEmpty)
                                      ? order.paymongoCheckoutUrl!
                                      : 'https://checkout.paymongo.com/${order.id}';

                              Future<void> openCheckout() async {
                                setPayCardState(() => isBusy = true);
                                try {
                                  var targetUrl =
                                      order.paymongoCheckoutUrl ?? '';
                                  if (isLiveConfigured &&
                                      (targetUrl.isEmpty ||
                                          checkoutId.isEmpty ||
                                          checkoutId.startsWith('cs_test_'))) {
                                    final session = await ref
                                        .read(ordersProvider.notifier)
                                        .createOrRefreshPayMongoSession(order);
                                    targetUrl = session.checkoutUrl;
                                    if (session.isSimulated &&
                                        session.apiError != null &&
                                        context.mounted) {
                                      ScaffoldMessenger.of(context)
                                          .showSnackBar(
                                        SnackBar(
                                          content: Text(
                                            'PayMongo API error: ${session.apiError}',
                                          ),
                                          behavior: SnackBarBehavior.floating,
                                        ),
                                      );
                                      return;
                                    }
                                  } else if (targetUrl.isEmpty) {
                                    targetUrl = checkoutUrl;
                                  }

                                  final launched =
                                      await openExternalUrl(targetUrl);
                                  if (!launched && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Allow popups or scan the QR code to open PayMongo Checkout.',
                                        ),
                                        behavior: SnackBarBehavior.floating,
                                      ),
                                    );
                                  }
                                } finally {
                                  if (context.mounted) {
                                    setPayCardState(() => isBusy = false);
                                  }
                                }
                              }

                              Future<void> verifyStatus() async {
                                setPayCardState(() => isBusy = true);
                                try {
                                  final status = await ref
                                      .read(ordersProvider.notifier)
                                      .verifyPayMongoPayment(
                                        order.id,
                                        checkoutId,
                                      );
                                  if (!context.mounted) return;
                                  final message = switch (status) {
                                    PaymentStatus.paid =>
                                      'Payment verified via PayMongo!',
                                    PaymentStatus.failed =>
                                      'PayMongo reported this payment as failed or expired.',
                                    _ =>
                                      'Payment is still awaiting completion on PayMongo.',
                                  };
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(message),
                                      behavior: SnackBarBehavior.floating,
                                    ),
                                  );
                                } finally {
                                  if (context.mounted) {
                                    setPayCardState(() => isBusy = false);
                                  }
                                }
                              }

                              return Container(
                                padding: const EdgeInsets.all(18),
                                margin: const EdgeInsets.only(bottom: 16),
                                decoration: BoxDecoration(
                                  color: cardBg,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color:
                                        AppColors.warn.withValues(alpha: 0.45),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: Colors.black.withValues(
                                        alpha: isDark ? 0.2 : 0.05,
                                      ),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                child: Column(
                                  children: [
                                    Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        const Icon(
                                          Icons.qr_code_2_rounded,
                                          color: AppColors.warn,
                                          size: 22,
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          'Scan QR to Pay via ${order.payment.label}',
                                          style: GoogleFonts.figtree(
                                            fontSize: 15,
                                            fontWeight: FontWeight.w700,
                                            color: inkCol,
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 14),
                                    Container(
                                      padding: const EdgeInsets.all(10),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(14),
                                      ),
                                      child: QrImageView(
                                        data: checkoutUrl,
                                        version: QrVersions.auto,
                                        size: 180.0,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Text(
                                      isLiveSession
                                          ? 'Continue to hosted checkout:'
                                          : 'Authorize sandbox payment:',
                                      style: GoogleFonts.figtree(
                                        fontSize: 12,
                                        color: muteCol,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    if (isLiveSession) ...[
                                      BrandButton(
                                        label: 'Open Hosted Checkout',
                                        trailing: peso(order.total),
                                        isLoading: isBusy,
                                        onPressed: isBusy ? null : openCheckout,
                                      ),
                                      const SizedBox(height: 10),
                                      SizedBox(
                                        width: double.infinity,
                                        child: GhostButton(
                                          label: 'Verify Payment Status',
                                          icon: Icons.verified_rounded,
                                          onPressed:
                                              isBusy ? null : verifyStatus,
                                        ),
                                      ),
                                    ] else ...[
                                      BrandButton(
                                        label: 'PAY',
                                        trailing: peso(order.total),
                                        onPressed: () {
                                          ref
                                              .read(ordersProvider.notifier)
                                              .completePayMongoPayment(
                                                order.id,
                                              );
                                        },
                                      ),
                                    ],
                                  ],
                                ),
                              );
                            },
                          ),
                        ],

                        Text(
                          order.type == OrderType.pickup
                              ? 'Pickup Order'
                              : order.type == OrderType.dineIn
                                  ? 'Dine-In Service'
                                  : 'Estimated Delivery',
                          style: GoogleFonts.figtree(
                            fontSize: 13,
                            color: muteCol,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          order.type == OrderType.pickup
                              ? 'Counter Pickup'
                              : order.type == OrderType.dineIn
                                  ? (order.tableNo ?? 'Open Seating')
                                  : etaEstimate.headline,
                          key: const Key('tracking_eta_headline'),
                          style: GoogleFonts.figtree(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: inkCol,
                            letterSpacing: -0.5,
                          ),
                        ),
                        if (order.status != OrderStatus.completed &&
                            order.status != OrderStatus.cancelled) ...[
                          const SizedBox(height: 2),
                          Text(
                            order.type == OrderType.delivery
                                ? '${etaEstimate.distanceKm.toStringAsFixed(1)} km away • Est. arrival ${DateFormat('h:mm a').format(etaEstimate.estimatedArrivalAt)}'
                                : 'Estimated prep: ${etaEstimate.headline}',
                            key: const Key('tracking_eta_meta'),
                            style: GoogleFonts.figtree(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: AppColors.crema,
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          _statusSubtitle(order),
                          style: GoogleFonts.figtree(
                            fontSize: 14,
                            color: muteCol,
                          ),
                        ),

                        // Mode-specific Visual Banner or Scooter Courier Graphic
                        if (order.type == OrderType.delivery)
                          const ScooterDeliveryGraphic()
                        else
                          Container(
                            margin: const EdgeInsets.symmetric(vertical: 14),
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: lineCol),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  width: 44,
                                  height: 44,
                                  decoration: BoxDecoration(
                                    color: AppColors.crema.withValues(alpha: 0.16),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Icon(
                                    order.type == OrderType.pickup
                                        ? Icons.store_mall_directory_rounded
                                        : Icons.table_restaurant_rounded,
                                    color: AppColors.crema,
                                    size: 24,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        order.type == OrderType.pickup
                                            ? 'Claim Code: ${_formatOrderCode(order.id).replaceFirst('Order ', '')}'
                                            : 'Table: ${order.tableNo ?? 'Open Seating'}',
                                        style: GoogleFonts.figtree(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w700,
                                          color: inkCol,
                                        ),
                                      ),
                                      Text(
                                        order.type == OrderType.pickup
                                            ? (order.branchName ?? 'CafeGO Cebu')
                                            : (order.serveware ?? 'For Here (Mug / Glass)'),
                                        style: GoogleFonts.figtree(
                                          fontSize: 12,
                                          color: muteCol,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),

                        if (order.type == OrderType.delivery &&
                            (order.driverName ?? '').isNotEmpty) ...[
                          Container(
                            margin: const EdgeInsets.only(bottom: 12),
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: cardBg,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: lineCol),
                            ),
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(8),
                                  decoration: BoxDecoration(
                                    color: AppColors.crema.withValues(alpha: 0.15),
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.two_wheeler_rounded,
                                    color: AppColors.crema,
                                    size: 20,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Rider: ${order.driverName}',
                                        style: GoogleFonts.figtree(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                          color: inkCol,
                                        ),
                                      ),
                                      Text(
                                        (order.driverPhone ?? '').isNotEmpty
                                            ? order.driverPhone!
                                            : 'On assigned Cebu delivery route',
                                        style: GoogleFonts.figtree(
                                          fontSize: 12,
                                          color: muteCol,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],

                        const SizedBox(height: 6),

                        // 4-Stage Horizontal Status Stepper
                        _buildHorizontalStepper(
                          orderType: order.type,
                          activeStepIndex: activeStepIndex,
                          brownAccent: brownAccent,
                          lightStepBg: lightStepBg,
                          inkCol: inkCol,
                          muteCol: muteCol,
                        ),

                        if (order.status == OrderStatus.cancelled) ...[
                          const SizedBox(height: 12),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: AppColors.bad.withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(
                                color: AppColors.bad.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Order Cancelled${(order.cancelledByRole ?? '').isNotEmpty ? ' by ${order.cancelledByRole}' : ''}',
                                  style: GoogleFonts.figtree(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: AppColors.bad,
                                  ),
                                ),
                                if ((order.cancelReason ?? '').trim().isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    'Reason: ${order.cancelReason}',
                                    style: GoogleFonts.figtree(
                                      fontSize: 12.5,
                                      color: inkCol,
                                    ),
                                  ),
                                ],
                                if (order.refundStatus != RefundStatus.none ||
                                    order.paymentStatus ==
                                        PaymentStatus.refunded) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    order.isRefundCompleted
                                        ? 'Refunded ${peso(order.refundAmount ?? order.total)}'
                                        : (order.refundStatus ==
                                                RefundStatus.failed
                                            ? 'Refund failed — Admin alerted'
                                            : 'Refund pending (${peso(order.refundAmount ?? order.total)})'),
                                    style: GoogleFonts.figtree(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: order.refundStatus ==
                                              RefundStatus.failed
                                          ? AppColors.bad
                                          : AppColors.ok,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ],

                        if (order.canCustomerCancel) ...[
                          const SizedBox(height: 16),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton.icon(
                              onPressed: () async {
                                final reason = await showCancelOrderDialog(
                                  context,
                                  order: order,
                                  isStaffOrAdmin: false,
                                );
                                if (reason == null || !context.mounted) return;
                                try {
                                  final res = await ref
                                      .read(ordersProvider.notifier)
                                      .cancelOrderWithReason(
                                        order.id,
                                        cancelReason: reason,
                                        asStaff: false,
                                      );
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          res.refundProcessed
                                              ? 'Order cancelled & refunded ${peso(res.refundAmount ?? order.total)}.'
                                              : 'Order cancelled.',
                                        ),
                                      ),
                                    );
                                  }
                                } catch (e) {
                                  if (context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Unable to cancel order: $e'),
                                      ),
                                    );
                                  }
                                }
                              },
                              icon: const Icon(
                                Icons.cancel_outlined,
                                size: 16,
                                color: AppColors.bad,
                              ),
                              label: Text(
                                'Cancel Order',
                                style: GoogleFonts.figtree(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.bad,
                                ),
                              ),
                            ),
                          ),
                        ],

                        const SizedBox(height: 20),

                        // Order Details Card
                        Container(
                          padding: const EdgeInsets.all(20),
                          decoration: BoxDecoration(
                            color: cardBg,
                            borderRadius: BorderRadius.circular(24),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black
                                    .withValues(alpha: isDark ? 0.2 : 0.04),
                                blurRadius: 12,
                                offset: const Offset(0, 4),
                              ),
                            ],
                            border: Border.all(
                              color: lineCol.withValues(alpha: 0.6),
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Order Details',
                                style: GoogleFonts.figtree(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: inkCol,
                                ),
                              ),
                              if (order.address != null &&
                                  order.address!.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Deliver to: ${order.address}',
                                  style: GoogleFonts.figtree(
                                    fontSize: 12.5,
                                    color: muteCol,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 16),
                              // List of items
                              ...order.items.map((item) {
                                final match = menuItems
                                    .where(
                                      (m) =>
                                          m.name.toLowerCase() ==
                                              item.name.toLowerCase() ||
                                          m.id == item.itemId,
                                    )
                                    .firstOrNull;
                                final imgUrl = match?.imageUrl;
                                final customSummary = item.customizationSummary;

                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 16),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 48,
                                        height: 48,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFF5EFE6),
                                          borderRadius:
                                              BorderRadius.circular(12),
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: (imgUrl != null &&
                                                imgUrl.isNotEmpty)
                                            ? Image.network(
                                                imgUrl,
                                                width: 48,
                                                height: 48,
                                                fit: BoxFit.cover,
                                                errorBuilder: (_, __, ___) =>
                                                    const Center(
                                                  child: CupIcon(
                                                    size: 24,
                                                    color: Color(0xFF5A3825),
                                                  ),
                                                ),
                                              )
                                            : const Center(
                                                child: CupIcon(
                                                  size: 24,
                                                  color: Color(0xFF5A3825),
                                                ),
                                              ),
                                      ),
                                      const SizedBox(width: 14),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${item.qty} x ${item.name}',
                                              style: GoogleFonts.figtree(
                                                fontSize: 15,
                                                fontWeight: FontWeight.w700,
                                                color: inkCol,
                                              ),
                                            ),
                                            if (customSummary.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 2),
                                                child: Text(
                                                  customSummary,
                                                  style: GoogleFonts.figtree(
                                                    fontSize: 12,
                                                    color: muteCol,
                                                  ),
                                                ),
                                              ),
                                            if (item.note.isNotEmpty)
                                              Padding(
                                                padding: const EdgeInsets.only(
                                                    top: 2),
                                                child: Text(
                                                  'Note: ${item.note}',
                                                  style: GoogleFonts.figtree(
                                                    fontSize: 11.5,
                                                    fontStyle: FontStyle.italic,
                                                    color: muteCol,
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                      Text(
                                        peso(item.total),
                                        style: GoogleFonts.figtree(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w700,
                                          color: inkCol,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }),

                              const SizedBox(height: 8),
                              Divider(color: lineCol.withValues(alpha: 0.8)),
                              const SizedBox(height: 12),

                              if (order.deliveryFee > 0 ||
                                  order.discount > 0) ...[
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Subtotal',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        color: muteCol,
                                      ),
                                    ),
                                    Text(
                                      peso(order.computedSubtotal),
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        color: inkCol,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                              ],
                              if (order.deliveryFee > 0) ...[
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Delivery Fee',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        color: muteCol,
                                      ),
                                    ),
                                    Text(
                                      peso(order.deliveryFee),
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        color: inkCol,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                              ],
                              if (order.discount > 0) ...[
                                Row(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      'Loyalty Discount',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        color: AppColors.ok,
                                      ),
                                    ),
                                    Text(
                                      '- ${peso(order.discount)}',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.ok,
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                              ],

                              // Total Row
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    'Total',
                                    style: GoogleFonts.figtree(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: inkCol,
                                    ),
                                  ),
                                  Text(
                                    peso(order.total),
                                    style: GoogleFonts.figtree(
                                      fontSize: 20,
                                      fontWeight: FontWeight.w800,
                                      color: inkCol,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              Builder(
                                builder: (context) {
                                  final emailedTo = order.isReceiptEmailed
                                      ? order.receiptSentTo!.trim()
                                      : (ReceiptEmailService.sentRecipientFor(
                                                  order.id) ??
                                              '')
                                          .trim();
                                  if (emailedTo.isEmpty) {
                                    return const SizedBox.shrink();
                                  }
                                  return Column(
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.mark_email_read_outlined,
                                            size: 16,
                                            color: AppColors.ok,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              'Receipt emailed to $emailedTo',
                                              style: GoogleFonts.figtree(
                                                fontSize: 12.5,
                                                fontWeight: FontWeight.w600,
                                                color: AppColors.ok,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 10),
                                    ],
                                  );
                                },
                              ),
                              GhostButton(
                                label: 'View / Email Receipt',
                                icon: Icons.receipt_long_outlined,
                                onPressed: () =>
                                    context.go('/order-receipt/${order.id}'),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 28),
                      ],
                    ),
                  );
          }

          final topHeader = ClipRect(
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
              child: Container(
                color: (isDark
                        ? const Color(0xFF1E1919)
                        : const Color(0xFFFAF7F2))
                    .withValues(alpha: 0.9),
                padding: EdgeInsets.fromLTRB(
                  16,
                  MediaQuery.of(context).padding.top + 8,
                  16,
                  12,
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.arrow_back_rounded,
                        color: inkCol,
                        size: 24,
                      ),
                      onPressed: () {
                        if (Navigator.of(context).canPop()) {
                          Navigator.of(context).pop();
                        } else {
                          context.go('/orders');
                        }
                      },
                    ),
                    Flexible(
                      child: Text(
                        isPickup ? 'Pickup Order' : 'Order Tracking',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: GoogleFonts.figtree(
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                          color: inkCol,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.more_vert_rounded,
                        color: inkCol,
                        size: 24,
                      ),
                      onPressed: () {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Order ref: ${order.id}')),
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          );

          if (isPickup) {
            return Column(
              children: [
                topHeader,
                Expanded(
                  child: buildOrderContent(null, showDragHandle: false),
                ),
              ],
            );
          }

          return Stack(
            children: [
              // Full-Screen Map (Delivery / Dine-In)
              Positioned.fill(
                child: LiveOrderMap(
                  height: double.infinity,
                  borderRadius: BorderRadius.zero,
                  branchLocation: branchCoords,
                  branchName:
                      order.branchName ?? LocationService.defaultBranch.name,
                  customerLocation: customerCoords,
                  riderLocation: riderCoords,
                  routeWaypoints: effectiveRoute?.waypoints,
                  distanceOverrideKm: effectiveRoute?.distanceKm,
                  etaOverrideMinutes: etaEstimate.totalMinutes,
                  includePrepInEta: order.status == OrderStatus.received ||
                      order.status == OrderStatus.preparing,
                  showRider: order.type == OrderType.delivery &&
                      (order.status == OrderStatus.ready ||
                          order.status == OrderStatus.outForDelivery ||
                          order.riderLat != null),
                ),
              ),

              // Draggable Bottom Sheet with Order Tracking Details
              DraggableScrollableSheet(
                initialChildSize: 0.42,
                minChildSize: 0.15,
                maxChildSize: 0.90,
                builder: (context, scrollController) {
                  return Container(
                    decoration: BoxDecoration(
                      color: bgCanvas,
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(28),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black
                              .withValues(alpha: isDark ? 0.35 : 0.12),
                          blurRadius: 18,
                          offset: const Offset(0, -4),
                        ),
                      ],
                    ),
                    child: buildOrderContent(
                      scrollController,
                      showDragHandle: true,
                    ),
                  );
                },
              ),

              // Floating Blurred Top App Bar
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: topHeader,
              ),
            ],
          );
        },
      ),
    );
  }

  String _statusSubtitle(Order order) {
    if (order.status == OrderStatus.cancelled) {
      return 'This order was cancelled.';
    }
    return switch (order.type) {
      OrderType.pickup => switch (order.status) {
          OrderStatus.received => order.paymentStatus == PaymentStatus.paid
              ? 'Order confirmed! Baristas will brew this shortly.'
              : 'Waiting for payment confirmation at counter or online.',
          OrderStatus.preparing => 'Baristas are crafting your pickup order.',
          OrderStatus.ready || OrderStatus.outForDelivery =>
            'Ready at the pickup counter! Show ${_formatOrderCode(order.id)}.',
          OrderStatus.completed => 'Picked up! Enjoy your daily comfort brew.',
          OrderStatus.cancelled => 'This order was cancelled.',
        },
      OrderType.dineIn => switch (order.status) {
          OrderStatus.received => order.paymentStatus == PaymentStatus.paid
              ? 'Order confirmed for ${order.tableNo ?? 'Open Seating'}.'
              : 'Please complete payment so baristas can start preparing.',
          OrderStatus.preparing =>
            'Crafting your order for ${order.tableNo ?? 'your table'}.',
          OrderStatus.ready || OrderStatus.outForDelivery =>
            'Ready to serve at ${order.tableNo ?? 'the counter'}!',
          OrderStatus.completed => 'Served! Enjoy your CafeGO experience.',
          OrderStatus.cancelled => 'This order was cancelled.',
        },
      OrderType.delivery => switch (order.status) {
          OrderStatus.received => order.paymentStatus == PaymentStatus.paid
              ? 'Order confirmed! Waiting for kitchen queue.'
              : (order.payment == PaymentMethod.cash
                  ? 'Order confirmed! Kitchen is preparing — pay cash on delivery.'
                  : 'Awaiting payment confirmation before prep starts.'),
          OrderStatus.preparing => 'Baristas are carefully crafting your order.',
          OrderStatus.ready => 'Order is ready and awaiting rider pickup!',
          OrderStatus.outForDelivery =>
            (order.driverName ?? '').trim().isNotEmpty
                ? 'Order picked up by ${order.driverName} — your order is on the way!'
                : 'Order picked up — your order is on the way!',
          OrderStatus.completed => 'Delivered! Enjoy your coffee.',
          OrderStatus.cancelled => 'This order was cancelled.',
        },
    };
  }

  Widget _buildHorizontalStepper({
    required OrderType orderType,
    required int activeStepIndex,
    required Color brownAccent,
    required Color lightStepBg,
    required Color inkCol,
    required Color muteCol,
  }) {
    final steps = switch (orderType) {
      OrderType.pickup => [
          (label: 'Confirmed', icon: Icons.check),
          (label: 'Preparing', icon: Icons.coffee_maker_rounded),
          (label: 'Ready', icon: Icons.storefront_rounded),
          (label: 'Picked Up', icon: Icons.check),
        ],
      OrderType.dineIn => [
          (label: 'Confirmed', icon: Icons.check),
          (label: 'Preparing', icon: Icons.coffee_maker_rounded),
          (label: 'Ready', icon: Icons.table_restaurant_rounded),
          (label: 'Served', icon: Icons.check),
        ],
      OrderType.delivery => [
          (label: 'Confirmed', icon: Icons.check),
          (label: 'Preparing', icon: Icons.coffee_maker_rounded),
          (label: 'Ready', icon: Icons.inventory_2_outlined),
          (label: 'On the way', icon: Icons.delivery_dining_rounded),
          (label: 'Delivered', icon: Icons.check),
        ],
    };

    return Column(
      children: [
        Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              left: 24,
              right: 24,
              top: 14,
              child: Row(
                children: List.generate(steps.length - 1, (i) {
                  final isPassed = i < activeStepIndex;
                  return Expanded(
                    child: Container(
                      height: 3,
                      color: isPassed ? const Color(0xFFC89568) : lightStepBg,
                    ),
                  );
                }),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: List.generate(steps.length, (index) {
                final isCompleted = index < activeStepIndex;
                final isCurrent = index == activeStepIndex;

                Color circleColor;
                Color iconColor;
                if (isCurrent) {
                  circleColor = brownAccent;
                  iconColor = Colors.white;
                } else if (isCompleted) {
                  circleColor = const Color(0xFFC89568);
                  iconColor = Colors.white;
                } else {
                  circleColor = lightStepBg;
                  iconColor = Colors.white.withValues(alpha: 0.9);
                }

                return Expanded(
                  child: Column(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: circleColor,
                          shape: BoxShape.circle,
                          boxShadow: isCurrent
                              ? [
                                  BoxShadow(
                                    color: brownAccent.withValues(alpha: 0.4),
                                    blurRadius: 8,
                                    offset: const Offset(0, 2),
                                  ),
                                ]
                              : null,
                        ),
                        child: Icon(
                          steps[index].icon,
                          size: 15,
                          color: iconColor,
                        ),
                      ),
                      const SizedBox(height: 8),
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          steps[index].label,
                          maxLines: 1,
                          style: GoogleFonts.figtree(
                            fontSize: steps.length > 4 ? 11 : 12,
                            fontWeight:
                                isCurrent ? FontWeight.w700 : FontWeight.w500,
                            color: isCurrent || isCompleted ? inkCol : muteCol,
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              }),
            ),
          ],
        ),
      ],
    );
  }
}

class _PaymentStatusBadge extends StatelessWidget {
  const _PaymentStatusBadge({required this.order});

  final Order order;

  @override
  Widget build(BuildContext context) {
    final isPaid = order.paymentStatus == PaymentStatus.paid;
    final isPending = order.paymentStatus == PaymentStatus.pending;

    final bgColor = isPaid
        ? AppColors.ok.withValues(alpha: 0.14)
        : isPending
            ? AppColors.warn.withValues(alpha: 0.15)
            : AppColors.crema.withValues(alpha: 0.15);
    final fgColor = isPaid
        ? AppColors.ok
        : isPending
            ? AppColors.warn
            : AppColors.crema;

    final statusText = isPaid
        ? 'PAID • ${order.payment.label}'
        : isPending
            ? 'PENDING • ${order.payment.label}'
            : order.payment.label;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Text(
        statusText,
        style: GoogleFonts.figtree(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: fgColor,
        ),
      ),
    );
  }
}

class _OrderRatingSheet extends ConsumerStatefulWidget {
  const _OrderRatingSheet({
    required this.order,
    required this.userId,
  });

  final Order order;
  final String userId;

  @override
  ConsumerState<_OrderRatingSheet> createState() => _OrderRatingSheetState();
}

class _OrderRatingSheetState extends ConsumerState<_OrderRatingSheet> {
  int _selectedRating = 5;
  final TextEditingController _commentController = TextEditingController();

  @override
  void dispose() {
    _commentController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? AppColors.cardDark : Colors.white;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;

    return Padding(
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
        decoration: BoxDecoration(
          color: cardBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: muteCol.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'How was your order?',
                style: GoogleFonts.figtree(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: inkCol,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Rate your CafeGO coffee experience',
                style: GoogleFonts.figtree(
                  fontSize: 14,
                  color: muteCol,
                ),
              ),
              const SizedBox(height: 18),
              Wrap(
                alignment: WrapAlignment.center,
                children: List.generate(5, (index) {
                  final starValue = index + 1;
                  return IconButton(
                    iconSize: 38,
                    icon: Icon(
                      starValue <= _selectedRating
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                      color: const Color(0xFFD49755),
                    ),
                    onPressed: () {
                      setState(() {
                        _selectedRating = starValue;
                      });
                    },
                  );
                }),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _commentController,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: 'Add an optional comment...',
                  hintStyle: GoogleFonts.figtree(fontSize: 14, color: muteCol),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: muteCol.withValues(alpha: 0.3),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(16),
                    borderSide: BorderSide(
                      color: muteCol.withValues(alpha: 0.3),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              BrandButton(
                label: 'Submit Review',
                onPressed: () async {
                  final messenger = ScaffoldMessenger.of(context);
                  final reviewText = _commentController.text.trim();
                  final ratingVal = _selectedRating.toDouble();
                  Navigator.pop(context);
                  try {
                    await ref.read(ratingRepositoryProvider).submitRating(
                          orderId: widget.order.id,
                          userId: widget.userId,
                          rating: ratingVal,
                          review: reviewText.isNotEmpty ? reviewText : null,
                        );
                    messenger.showSnackBar(
                      const SnackBar(
                        content: Text('Thanks for rating!'),
                      ),
                    );
                  } catch (e) {
                    messenger.showSnackBar(
                      SnackBar(content: Text('Failed to submit rating: $e')),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}
