import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:intl/intl.dart';
import 'package:latlong2/latlong.dart';

import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/core/errors/failures.dart';
import 'package:orderacoffee/core/philippine_phone_input_formatter.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/delivery_eta_calculator.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import 'package:orderacoffee/frontend/widgets/philippine_phone_field.dart';
import 'package:orderacoffee/frontend/widgets/stripe_payment_sheet.dart';
import '../auth/auth_provider.dart';
import '../cart/cart_provider.dart';
import '../orders/orders_provider.dart';

class CheckoutScreen extends ConsumerStatefulWidget {
  const CheckoutScreen({super.key});

  @override
  ConsumerState<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends ConsumerState<CheckoutScreen> {
  static const List<String> _tableOptions = [
    'Open Seating',
    'Table 1',
    'Table 2',
    'Table 3',
    'Table 4',
    'Table 5',
    'Table 6',
    'Bar Counter',
    'Al Fresco',
  ];

  static const List<String> _servewareOptions = [
    'For Here (Mug / Glass)',
    'To-Go Cup',
  ];

  static const List<String> _deliveryQuickNotes = [
    'Meet at lobby',
    'Leave at guardhouse',
    'Call upon arrival',
  ];

  OrderType _selectedType = OrderType.pickup;
  PaymentMethod? _selectedPayment;
  CafeBranch _selectedBranch = kCafeBranches.first;
  LatLng _deliveryCoords = LocationService.defaultCustomerCoordinates;
  String _selectedTable = 'Open Seating';
  String _selectedServeware = 'For Here (Mug / Glass)';
  bool _applyLoyaltyDiscount = false;
  String _orderNote = '';
  final _addressController = TextEditingController();
  String _receiptEmail = '';
  bool _callUponArrivalActive = false;
  String _arrivalBackupPhone = '';
  bool _hasAutoDetectedDeliveryGps = false;
  bool _isLocatingGps = false;
  bool _isGeocodingAddress = false;
  bool _coordsExplicitlyPicked = false;
  GpsLocationStatus? _lastGpsStatus;
  String? _validationError;
  RouteMetrics? _resolvedRoute;
  LatLng? _resolvedRouteOrigin;
  LatLng? _resolvedRouteDest;
  int _routeRequestSeq = 0;

  // Pickup sub-choice: 'To-Go' or 'Dine-In'
  String _pickupSubChoice = 'To-Go';
  bool _isSubmittingOrder = false;

  @override
  void initState() {
    super.initState();
    unawaited(StripeConfig.loadRuntimeKeys());
    final profile = ref.read(authProvider).profile;
    _receiptEmail = profile?.email ?? '';
  }

  /// Extracts canonical 10-digit PH mobile string (`9XXXXXXXXX`) from stored phone.
  String _extractPh10Digits(String raw) {
    var digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.startsWith('63') && digits.length > 2) {
      digits = digits.substring(2);
    } else if (digits.startsWith('09') && digits.length >= 2) {
      digits = digits.substring(1);
    }
    if (digits.length > 10) {
      digits = digits.substring(digits.length - 10);
    }
    return digits;
  }

  String _formatPhDisplay(String raw) {
    final digits = _extractPh10Digits(raw);
    if (digits.length == 10 && digits.startsWith('9')) {
      return '+63 ${PhilippinePhoneInputFormatter.formatDigits(digits)}';
    }
    return raw.trim();
  }

  @override
  void dispose() {
    _addressController.dispose();
    super.dispose();
  }

  String _resolveAvailableTable(List<Order> allOrders) {
    if (!OrderRepository.isTableOccupiedForBranch(
      _selectedBranch.id,
      _selectedTable,
      allOrders,
    )) {
      return _selectedTable;
    }
    return _tableOptions.firstWhere(
      (t) => !OrderRepository.isTableOccupiedForBranch(
        _selectedBranch.id,
        t,
        allOrders,
      ),
      orElse: () => 'Open Seating',
    );
  }

  PaymentMethod get _effectivePayment {
    if (_selectedType != OrderType.delivery) {
      // In-store orders (Pickup To-Go & Dine-In) require an online payment method.
      if (_selectedPayment != null &&
          _selectedPayment != PaymentMethod.cash &&
          _selectedPayment!.isOnlinePayment) {
        return _selectedPayment!;
      }
      return PaymentMethod.gcash;
    }
    if (_selectedPayment == PaymentMethod.cash ||
        (_selectedPayment != null && _selectedPayment!.isOnlinePayment)) {
      return _selectedPayment!;
    }
    return PaymentMethod.cash;
  }

  bool _isFormValid() {
    if (_selectedType == OrderType.delivery &&
        _addressController.text.trim().isEmpty) {
      return false;
    }
    return true;
  }

  double _computeSubtotal(double cartTotal) => cartTotal;

  RouteMetrics _effectiveDeliveryRoute() {
    if (_resolvedRoute != null &&
        _resolvedRouteOrigin == _selectedBranch.coordinates &&
        _resolvedRouteDest == _deliveryCoords) {
      return _resolvedRoute!;
    }
    return DeliveryEtaCalculator.estimateRouteFallback(
      _selectedBranch.coordinates,
      _deliveryCoords,
    );
  }

  Future<void> _refreshRouteEstimate() async {
    if (_selectedType != OrderType.delivery) return;
    final origin = _selectedBranch.coordinates;
    final dest = _deliveryCoords;
    final seq = ++_routeRequestSeq;
    final metrics =
        await ref.read(locationServiceProvider).fetchRoadRoute(origin, dest);
    if (!mounted || seq != _routeRequestSeq) return;
    setState(() {
      _resolvedRoute = metrics;
      _resolvedRouteOrigin = origin;
      _resolvedRouteDest = dest;
    });
  }

  DeliveryEtaEstimate _computeCheckoutEta({
    required int itemCount,
    required List<Order> allOrders,
  }) {
    final activeQueue = DeliveryEtaCalculator.countActiveBranchQueue(
      allOrders,
      branchId: _selectedBranch.id,
    );
    return DeliveryEtaCalculator.computeEstimate(
      type: _selectedType,
      status: OrderStatus.received,
      itemCount: itemCount,
      activeQueueCount: activeQueue,
      route: _selectedType == OrderType.delivery
          ? _effectiveDeliveryRoute()
          : null,
      now: DateTime.now(),
    );
  }

  double _computeDeliveryFee(double subtotal) {
    if (_selectedType != OrderType.delivery) return 0.0;
    if (subtotal >= kFreeDeliveryThreshold) return 0.0;
    return LocationService.computeDeliveryFeeForKm(
      _effectiveDeliveryRoute().distanceKm,
    );
  }

  double _computeDiscount(double subtotal, bool canRedeem) {
    if (!canRedeem || !_applyLoyaltyDiscount) return 0.0;
    return kLoyaltyRewardDiscount > subtotal
        ? subtotal
        : kLoyaltyRewardDiscount;
  }

  Future<void> _detectGpsLocation({bool autoTriggered = false}) async {
    if (_isLocatingGps) return;
    final locSvc = ref.read(locationServiceProvider);
    setState(() => _isLocatingGps = true);

    final outcome = await locSvc.detectCurrentLocation();
    if (!mounted) return;

    if (outcome.isSuccess && outcome.coordinates != null) {
      final coords = outcome.coordinates!;
      final nearest = LocationService.findNearestBranch(coords);
      final currentAddr = _addressController.text.trim();
      final shouldReplaceAddr = currentAddr.isEmpty ||
          currentAddr.startsWith('Pinned Location') ||
          currentAddr.startsWith('Pinned (');

      setState(() {
        _isLocatingGps = false;
        _lastGpsStatus = GpsLocationStatus.success;
        _deliveryCoords = coords;
        _coordsExplicitlyPicked = true;
        _selectedBranch = nearest;
        if (shouldReplaceAddr) {
          _addressController.text =
              'Pinned Location (${coords.latitude.toStringAsFixed(4)}, ${coords.longitude.toStringAsFixed(4)})';
        }
        _validationError = null;
      });
      unawaited(_refreshRouteEstimate());

      if (shouldReplaceAddr) {
        final resolved = await locSvc.reverseGeocode(coords);
        if (!mounted || resolved == null || resolved.isEmpty) return;
        final latestAddr = _addressController.text.trim();
        if (latestAddr.isEmpty || latestAddr.startsWith('Pinned Location')) {
          setState(() {
            _addressController.text = resolved;
          });
        }
      }
      return;
    }

    setState(() {
      _isLocatingGps = false;
      _lastGpsStatus = outcome.status;
    });

    if (outcome.status == GpsLocationStatus.serviceDisabled ||
        outcome.status == GpsLocationStatus.permissionDenied ||
        outcome.status == GpsLocationStatus.permissionDeniedForever) {
      await _showLocationPromptDialog(outcome.status, locSvc);
    } else if (!autoTriggered && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Unable to read GPS right now. Tap the map to pin your location or enter your address.',
          ),
        ),
      );
    }
  }

  Future<void> _geocodeTypedAddress({bool silent = false}) async {
    final text = _addressController.text.trim();
    if (text.isEmpty || _isGeocodingAddress) return;
    setState(() => _isGeocodingAddress = true);
    final coords = await ref.read(locationServiceProvider).geocodeAddress(text);
    if (!mounted) return;
    if (coords != null) {
      setState(() {
        _isGeocodingAddress = false;
        _deliveryCoords = coords;
        _coordsExplicitlyPicked = true;
        _selectedBranch = LocationService.findNearestBranch(coords);
        _validationError = null;
      });
      unawaited(_refreshRouteEstimate());
      return;
    }
    setState(() => _isGeocodingAddress = false);
    if (!silent) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not find that address on the map. Tap the map to set your pin manually.',
          ),
        ),
      );
    }
  }

  Future<void> _showLocationPromptDialog(
    GpsLocationStatus status,
    LocationService locSvc,
  ) async {
    final isServiceOff = status == GpsLocationStatus.serviceDisabled;
    final isDeniedForever = status == GpsLocationStatus.permissionDeniedForever;

    await showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.location_off_rounded, color: AppColors.warn),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isServiceOff
                      ? 'Device Location Is Off'
                      : 'Location Permission Needed',
                  style: GoogleFonts.figtree(
                    fontWeight: FontWeight.w800,
                    fontSize: 17,
                  ),
                ),
              ),
            ],
          ),
          content: Text(
            isServiceOff
                ? 'Turn on device GPS so CafeGO can automatically detect your delivery address and nearest branch. You can also drop a pin on the map or type your address manually.'
                : 'Allow location access for CafeGO to auto-detect your delivery pin. You can open Settings to enable it or enter your address manually.',
            style: GoogleFonts.figtree(fontSize: 13.5, height: 1.4),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Enter Manually'),
            ),
            if (!isServiceOff && !isDeniedForever)
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  unawaited(_detectGpsLocation());
                },
                child: const Text('Try Again'),
              ),
            FilledButton.icon(
              icon: const Icon(Icons.settings_outlined, size: 17),
              label: Text(
                isServiceOff ? 'Location Settings' : 'App Settings',
              ),
              onPressed: () async {
                Navigator.of(ctx).pop();
                if (isServiceOff) {
                  await locSvc.openLocationSettings();
                } else {
                  await locSvc.openAppSettings();
                }
              },
            ),
          ],
        );
      },
    );
  }

  Future<void> _promptOrderNote() async {
    String draftNote = _orderNote;
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final controller = TextEditingController(text: draftNote);
        return AlertDialog(
          title: Text(
            'Order Note',
            style: GoogleFonts.figtree(fontWeight: FontWeight.w700),
          ),
          content: TextField(
            controller: controller,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'E.g. Extra napkins, gate code, call upon arrival...',
            ),
            onChanged: (val) => draftNote = val,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
              child: const Text('Save Note'),
            ),
          ],
        );
      },
    );

    if (result != null && mounted) {
      setState(() {
        _orderNote = result;
      });
    }
  }

  Future<void> _showCallUponArrivalCard({
    required String customerName,
    required String customerPhone,
  }) async {
    final syncedPrimary = _formatPhDisplay(customerPhone);
    final primaryDigits = _extractPh10Digits(customerPhone);
    final formKey = GlobalKey<FormState>();
    final backupCtrl = TextEditingController(
      text: PhilippinePhoneInputFormatter.formatDigits(
        _extractPh10Digits(_arrivalBackupPhone),
      ),
    );

    final addressDisplay = _addressController.text.trim().isNotEmpty
        ? _addressController.text.trim()
        : 'Pinned Cebu Location (${_deliveryCoords.latitude.toStringAsFixed(4)}, ${_deliveryCoords.longitude.toStringAsFixed(4)})';
    final nameDisplay =
        customerName.trim().isNotEmpty ? customerName.trim() : 'Customer';

    final saved = await showDialog<String?>(
      context: context,
      builder: (ctx) {
        final isDark = Theme.of(ctx).brightness == Brightness.dark;
        final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
        final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
        final surfaceCol = isDark
            ? const Color(0xFF282020)
            : const Color(0xFFF6F0EA);

        return AlertDialog(
          title: Row(
            children: [
              const Icon(
                Icons.phone_in_talk_rounded,
                color: AppColors.crema,
                size: 22,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Call Upon Arrival',
                  style: GoogleFonts.figtree(
                    fontWeight: FontWeight.w800,
                    fontSize: 18,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: surfaceCol,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Customer Information',
                          style: GoogleFonts.figtree(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: muteCol,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Name: $nameDisplay',
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: inkCol,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Address: $addressDisplay',
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            color: inkCol,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Primary Phone (Synced from Account)',
                    style: GoogleFonts.figtree(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: muteCol,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    key: const Key('call_upon_arrival_primary_phone'),
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: surfaceCol,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: muteCol.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.lock_outline_rounded,
                          size: 16,
                          color: AppColors.crema,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            syncedPrimary.isNotEmpty
                                ? syncedPrimary
                                : 'No phone on account yet',
                            style: GoogleFonts.figtree(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: syncedPrimary.isNotEmpty
                                  ? inkCol
                                  : AppColors.bad,
                            ),
                          ),
                        ),
                        if (syncedPrimary.isEmpty)
                          TextButton(
                            onPressed: () {
                              Navigator.of(ctx).pop();
                              context.go('/profile');
                            },
                            child: const Text('Add'),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Extra / Backup Number (Optional)',
                    style: GoogleFonts.figtree(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: muteCol,
                    ),
                  ),
                  const SizedBox(height: 6),
                  PhilippinePhoneField(
                    controller: backupCtrl,
                    validator: (val) {
                      final trimmed = (val ?? '').trim();
                      if (trimmed.isEmpty) return null; // Optional field
                      final digits = trimmed.replaceAll(RegExp(r'\D'), '');
                      if (digits.length != 10 || !digits.startsWith('9')) {
                        return 'Enter a valid 10-digit number starting with 9';
                      }
                      if (primaryDigits.isNotEmpty && digits == primaryDigits) {
                        return 'Backup number should differ from primary phone';
                      }
                      return null;
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (!(formKey.currentState?.validate() ?? true)) return;
                final backupDigits =
                    backupCtrl.text.replaceAll(RegExp(r'\D'), '');
                final formattedBackup = backupDigits.isEmpty
                    ? ''
                    : '+63 ${PhilippinePhoneInputFormatter.formatDigits(backupDigits)}';
                Navigator.of(ctx).pop(formattedBackup);
              },
              child: const Text('Confirm'),
            ),
          ],
        );
      },
    );

    if (saved != null && mounted) {
      setState(() {
        _callUponArrivalActive = true;
        _arrivalBackupPhone = saved;

        final parts = _orderNote
            .split(' • ')
            .where((p) =>
                p.trim().isNotEmpty &&
                !p.trim().startsWith('Call upon arrival'))
            .toList();
        final phoneParts = <String>[
          if (syncedPrimary.isNotEmpty) 'Phone: $syncedPrimary',
          if (saved.isNotEmpty) 'Backup: $saved',
        ];
        final callSegment = phoneParts.isEmpty
            ? 'Call upon arrival'
            : 'Call upon arrival (${phoneParts.join(', ')})';
        parts.add(callSegment);
        _orderNote = parts.join(' • ');
      });
    }
  }

  Future<void> _handlePlaceOrder() async {
    if (_isSubmittingOrder || ref.read(ordersProvider).isPlacingOrder) return;

    if (!_isFormValid()) {
      setState(() {
        _validationError = 'Enter a delivery address to continue.';
      });
      return;
    }

    final cart = ref.read(cartProvider);
    if (cart.lines.isEmpty) return;

    setState(() {
      _isSubmittingOrder = true;
      _validationError = null;
    });

    final authState = ref.read(authProvider);
    final user = authState.profile;
    var resolvedUserId = user?.uid.trim() ?? '';
    if (resolvedUserId.isEmpty) {
      try {
        resolvedUserId = FirebaseAuth.instance.currentUser?.uid.trim() ?? '';
      } catch (_) {}
    }
    if (Firebase.apps.isNotEmpty && resolvedUserId.isEmpty) {
      setState(() {
        _isSubmittingOrder = false;
        _validationError = 'Please sign in again before placing an order.';
      });
      return;
    }
    final userId = resolvedUserId;
    final userName = user?.name ?? 'Customer';
    final typedEmail = _receiptEmail.trim();
    final userEmail = typedEmail.isNotEmpty ? typedEmail : (user?.email ?? '');

    final canRedeem =
        (user?.stamps ?? 0) >= 8 || authState.activeRewardCode != null;
    final subtotal = _computeSubtotal(cart.total);
    final discount = _computeDiscount(subtotal, canRedeem);
    final paymentMethod = _effectivePayment;

    String? rewardCode = authState.activeRewardCode;
    bool redeemedInThisAttempt = false;

    final orderItems = cart.lines.map((line) {
      return OrderItem(
        itemId: line.itemId,
        name: line.name,
        customizations: line.customizations.toMap(),
        qty: line.qty,
        unitPrice: line.unitPrice,
        note: line.note,
      );
    }).toList();

    try {
      if (_selectedType == OrderType.delivery && !_coordsExplicitlyPicked) {
        await _geocodeTypedAddress(silent: true);
        if (!mounted) return;
      }
      if (_selectedType == OrderType.delivery) {
        await _refreshRouteEstimate();
        if (!mounted) return;
      }
      if (discount > 0 && rewardCode == null && (user?.stamps ?? 0) >= 8) {
        rewardCode = await ref.read(authProvider.notifier).redeemStamps();
        redeemedInThisAttempt = true;
      }

      final allOrdersForTable =
          ref.read(allOrdersStreamProvider).valueOrNull ?? const <Order>[];
      final resolvedTable = _resolveAvailableTable(allOrdersForTable);
      final rawPrimaryPhone = _formatPhDisplay(user?.phone ?? '');
      final cleanCustomerPhone = rawPrimaryPhone.trim();
      final cleanBackupPhone = _arrivalBackupPhone.trim();
      final totalItemQty = cart.lines.fold<int>(0, (acc, l) => acc + l.qty);
      final checkoutEta = _computeCheckoutEta(
        itemCount: totalItemQty,
        allOrders: allOrdersForTable,
      );
      final resolvedDeliveryFee = _computeDeliveryFee(subtotal);

      final draft = OrderDraft(
        userId: userId,
        userName: userName,
        userEmail: userEmail,
        customerPhone: cleanCustomerPhone.isNotEmpty ? cleanCustomerPhone : null,
        customerBackupPhone: cleanBackupPhone.isNotEmpty ? cleanBackupPhone : null,
        items: orderItems,
        type: _selectedType,
        tableNo: _selectedType == OrderType.dineIn ? resolvedTable : null,
        address: _selectedType == OrderType.delivery
            ? _addressController.text.trim()
            : null,
        payment: paymentMethod,
        note: _orderNote,
        subtotal: subtotal,
        deliveryFee: resolvedDeliveryFee,
        discount: discount,
        rewardCode: discount > 0 ? (rewardCode ?? 'CAFEGO-8STAMPS') : null,
        branchId: _selectedBranch.id,
        branchName: _selectedBranch.name,
        branchLat: _selectedBranch.coordinates.latitude,
        branchLng: _selectedBranch.coordinates.longitude,
        deliveryLat: _selectedType == OrderType.delivery
            ? _deliveryCoords.latitude
            : null,
        deliveryLng: _selectedType == OrderType.delivery
            ? _deliveryCoords.longitude
            : null,
        pickupTime: null,
        serveware:
            _selectedType == OrderType.dineIn ? _selectedServeware : null,
        estimatedDistanceKm:
            _selectedType == OrderType.delivery ? checkoutEta.distanceKm : null,
        estimatedPrepMinutes: checkoutEta.prepMinutes,
        estimatedTravelMinutes: _selectedType == OrderType.delivery
            ? checkoutEta.travelMinutes
            : 0,
        estimatedTotalMinutes: checkoutEta.totalMinutes,
        estimatedDeliveryAt: checkoutEta.estimatedArrivalAt,
      );

      final orderId = await ref.read(ordersProvider.notifier).placeOrder(draft);
      if (!mounted) return;

      final ordersStateAfterPlace = ref.read(ordersProvider);
      final stripeIntent = ordersStateAfterPlace.lastStripeIntent;
      final paymongoSession = ordersStateAfterPlace.lastPaymongoSession;
      if (paymentMethod.isOnlinePayment) {
        final referenceId = paymongoSession?.id ??
            stripeIntent?.id ??
            'sandbox_${paymentMethod.value}_$orderId';
        final paid = await showOnlinePaymentSheet(
          context: context,
          ref: ref,
          orderId: orderId,
          paymentMethod: paymentMethod,
          referenceId: referenceId,
          initialIntent: stripeIntent,
          amount: draft.total,
        );
        if (!paid) {
          await ref.read(ordersProvider.notifier).cancelAbandonedOnlineOrder(
                orderId,
                paymentIntentId: stripeIntent?.id,
              );
          if (discount > 0 && redeemedInThisAttempt) {
            final currentStamps = ref.read(authProvider).profile?.stamps ?? 0;
            if (currentStamps < (user?.stamps ?? 0)) {
              await ref.read(authProvider.notifier).refundRedeemedStamps(
                    count: 8,
                    restoreRewardCode: rewardCode,
                  );
            }
          }
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content:
                    Text('Payment cancelled. Your cart items are still saved.'),
              ),
            );
          }
          return;
        }
      }

      if (discount > 0) {
        ref.read(authProvider.notifier).clearActiveRewardCode();
      }
      ref.read(cartProvider.notifier).clear();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Order placed successfully!')),
        );
        context.go('/order/$orderId');
      }
    } catch (e) {
      if (redeemedInThisAttempt) {
        await ref.read(authProvider.notifier).refundRedeemedStamps();
      }
      if (mounted) {
        final formatted = formatErrorMessage(e);
        final message = formatted.startsWith('Firestore permission denied')
            ? formatted
            : 'Failed to place order: $formatted';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.redAccent.shade700,
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmittingOrder = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;

    final cart = ref.watch(cartProvider);
    final ordersState = ref.watch(ordersProvider);
    final authState = ref.watch(authProvider);
    final allOrders =
        ref.watch(allOrdersStreamProvider).valueOrNull ?? const <Order>[];
    final user = authState.profile;
    final effectiveTable = _resolveAvailableTable(allOrders);

    final paymentMethod = _effectivePayment;
    final paymentLabel = paymentMethod.label;

    final subtotal = _computeSubtotal(cart.total);
    final deliveryFee = _computeDeliveryFee(subtotal);
    final totalItemQty = cart.lines.fold<int>(0, (acc, l) => acc + l.qty);
    final checkoutEta = _computeCheckoutEta(
      itemCount: totalItemQty,
      allOrders: allOrders,
    );
    final deliveryRoute = _selectedType == OrderType.delivery
        ? _effectiveDeliveryRoute()
        : null;
    final canRedeem =
        (user?.stamps ?? 0) >= 8 || authState.activeRewardCode != null;
    final discount = _computeDiscount(subtotal, canRedeem);
    final grandTotal =
        (subtotal + deliveryFee - discount).clamp(0.0, double.infinity);

    final needAddr = _selectedType == OrderType.delivery &&
        _addressController.text.trim().isEmpty;
    final canPlace = !needAddr && cart.lines.isNotEmpty;

    final bgCol = isDark ? AppColors.bgDark : AppColors.bgLight;

    const availablePaymentMethods = [
      PaymentMethod.cash,
      PaymentMethod.gcash,
      PaymentMethod.maya,
      PaymentMethod.card,
    ];

    return Scaffold(
      backgroundColor: bgCol,
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          children: [
            Row(
              children: [
                GhostButton(
                  label: 'Back to cart',
                  icon: Icons.arrow_back_rounded,
                  onPressed: () => context.go('/cart'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'Checkout',
              style: GoogleFonts.playfairDisplay(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: inkCol,
              ),
            ),
            const SizedBox(height: 14),
            // Order Type Segmented Control
            Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: lineCol),
              ),
              child: Row(
                children: [
                  _OrderTypeSegment(
                    label: 'Pickup',
                    isSelected: _selectedType != OrderType.delivery,
                    onTap: () => setState(() {
                      _selectedType = _pickupSubChoice == 'Dine-In'
                          ? OrderType.dineIn
                          : OrderType.pickup;
                      _validationError = null;
                    }),
                  ),
                  _OrderTypeSegment(
                    label: 'Delivery',
                    isSelected: _selectedType == OrderType.delivery,
                    onTap: () {
                      setState(() {
                        _selectedType = OrderType.delivery;
                        _validationError = null;
                      });
                      unawaited(_refreshRouteEstimate());
                      if (!_hasAutoDetectedDeliveryGps) {
                        _hasAutoDetectedDeliveryGps = true;
                        unawaited(_detectGpsLocation(autoTriggered: true));
                      }
                    },
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),
            // Pickup Sub-Choice: To-Go or Dine-In (shown for in-store Pickup / Dine-In)
            if (_selectedType != OrderType.delivery) ...[
              Text(
                'Pickup Type',
                style: GoogleFonts.figtree(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: muteCol,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: ['To-Go', 'Dine-In'].map((type) {
                  final isSelected = _pickupSubChoice == type;
                  return ChoiceChip(
                    label: Text(
                      type,
                      style: GoogleFonts.figtree(
                        fontSize: 13,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w500,
                        color: isSelected ? cardBg : inkCol,
                      ),
                    ),
                    selected: isSelected,
                    selectedColor: inkCol,
                    backgroundColor: cardBg,
                    onSelected: (_) => setState(() {
                      _pickupSubChoice = type;
                      _selectedType = type == 'Dine-In'
                          ? OrderType.dineIn
                          : OrderType.pickup;
                    }),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
            ],
            // CafeGO Branch Selector (Disabled - Nearest Branch Only)
            Text(
              'Your Nearest Branch',
              style: GoogleFonts.figtree(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: muteCol,
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                itemExtent: 160,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: ChoiceChip(
                      label: Text(
                        _selectedBranch.name.replaceFirst('CafeGO ', ''),
                        style: GoogleFonts.figtree(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: cardBg,
                        ),
                      ),
                      selected: true,
                      selectedColor: inkCol,
                      backgroundColor: cardBg,
                      onSelected: null, // Disabled
                    ),
                  ),
                ],
              ),
            ),

            // Conditional Inputs by OrderType (Pickup / Dine-in / Delivery)
            if (_selectedType != OrderType.delivery) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: lineCol),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          _selectedType == OrderType.dineIn
                              ? Icons.table_restaurant_outlined
                              : Icons.store_mall_directory_outlined,
                          size: 20,
                          color: AppColors.crema,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _selectedBranch.name,
                                style: GoogleFonts.figtree(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w700,
                                  color: inkCol,
                                ),
                              ),
                              Text(
                                '${_selectedBranch.address} • ${_selectedBranch.hours}',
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
                    if (_selectedType == OrderType.dineIn) ...[
                      const SizedBox(height: 12),
                      Text(
                        'Table Seating',
                        style: GoogleFonts.figtree(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: muteCol,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: cardBg,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: lineCol),
                        ),
                        child: DropdownButtonHideUnderline(
                          child: DropdownButton<String>(
                            value: effectiveTable,
                            isExpanded: true,
                            items: _tableOptions.map((table) {
                              final occupied =
                                  OrderRepository.isTableOccupiedForBranch(
                                _selectedBranch.id,
                                table,
                                allOrders,
                              );
                              final statusText =
                                  occupied ? 'Occupied' : 'Available';
                              return DropdownMenuItem<String>(
                                value: table,
                                enabled: !occupied || table == effectiveTable,
                                child: Text(
                                  '$table • $statusText',
                                  style: GoogleFonts.figtree(
                                    fontSize: 13,
                                    color: occupied ? muteCol : inkCol,
                                  ),
                                ),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setState(() => _selectedTable = val);
                              }
                            },
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Serveware',
                        style: GoogleFonts.figtree(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: muteCol,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: _servewareOptions.map((opt) {
                          final isSel = _selectedServeware == opt;
                          return ChoiceChip(
                            label: Text(
                              opt,
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                fontWeight:
                                    isSel ? FontWeight.w700 : FontWeight.w500,
                                color: isSel ? cardBg : inkCol,
                              ),
                            ),
                            selected: isSel,
                            selectedColor: inkCol,
                            backgroundColor: cardBg,
                            onSelected: (_) =>
                                setState(() => _selectedServeware = opt),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ],
            if (_selectedType == OrderType.delivery) ...[
              const SizedBox(height: 12),
              if (user != null && user.addresses.isNotEmpty) ...[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: user.addresses.map((addr) {
                    return ActionChip(
                      avatar: const Icon(Icons.bookmark_outline, size: 15),
                      label: Text(
                        '${addr.label}: ${addr.addressLine}',
                        style: GoogleFonts.figtree(fontSize: 12),
                      ),
                      onPressed: () {
                        setState(() {
                          _addressController.text = addr.addressLine;
                          if (addr.lat != null && addr.lng != null) {
                            _deliveryCoords = LatLng(addr.lat!, addr.lng!);
                            _coordsExplicitlyPicked = true;
                            _selectedBranch =
                                LocationService.findNearestBranch(_deliveryCoords);
                          }
                          _validationError = null;
                        });
                        unawaited(_refreshRouteEstimate());
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
              ],
              TextField(
                controller: _addressController,
                keyboardType: TextInputType.text,
                textCapitalization: TextCapitalization.words,
                onChanged: (_) => setState(() {
                  _validationError = null;
                  _coordsExplicitlyPicked = false;
                }),
                decoration: InputDecoration(
                  hintText: 'Delivery address (Street, Barangay, Cebu City)',
                  prefixIcon: const Icon(Icons.location_on_outlined, size: 20),
                  suffixIcon: _isGeocodingAddress
                      ? const Padding(
                          padding: EdgeInsets.all(12),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      : IconButton(
                          tooltip: 'Locate Address on Map',
                          icon: const Icon(Icons.search_rounded, size: 20),
                          onPressed: () => _geocodeTypedAddress(),
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (_isLocatingGps) ...[
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Detecting your GPS location...',
                      style: GoogleFonts.figtree(fontSize: 12, color: muteCol),
                    ),
                  ] else if (_lastGpsStatus ==
                          GpsLocationStatus.serviceDisabled ||
                      _lastGpsStatus == GpsLocationStatus.permissionDenied ||
                      _lastGpsStatus ==
                          GpsLocationStatus.permissionDeniedForever) ...[
                    const Icon(
                      Icons.location_off_outlined,
                      size: 15,
                      color: AppColors.warn,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        _lastGpsStatus == GpsLocationStatus.serviceDisabled
                            ? 'Device GPS is off — enable GPS or drop a map pin.'
                            : 'Location access denied — open Settings or enter manually.',
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          color: AppColors.warn,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () {
                        final locSvc = ref.read(locationServiceProvider);
                        if (_lastGpsStatus ==
                            GpsLocationStatus.serviceDisabled) {
                          locSvc.openLocationSettings();
                        } else {
                          locSvc.openAppSettings();
                        }
                      },
                      child: const Text('Settings'),
                    ),
                  ] else ...[
                    Icon(Icons.my_location_rounded, size: 14, color: muteCol),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Tap map to pin or use GPS to auto-detect.',
                        style: GoogleFonts.figtree(
                          fontSize: 12,
                          color: muteCol,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => _detectGpsLocation(),
                      child: const Text('Use GPS'),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              LiveOrderMap(
                height: 200,
                branchLocation: _selectedBranch.coordinates,
                branchName: _selectedBranch.name,
                customerLocation: _deliveryCoords,
                routeWaypoints: deliveryRoute?.waypoints,
                distanceOverrideKm: deliveryRoute?.distanceKm,
                etaOverrideMinutes: checkoutEta.totalMinutes,
                includePrepInEta: true,
                onLocationPicked: (latLng) {
                  setState(() {
                    _deliveryCoords = latLng;
                    _coordsExplicitlyPicked = true;
                    if (_addressController.text.trim().isEmpty) {
                      _addressController.text =
                          'Pinned (${latLng.latitude.toStringAsFixed(4)}, ${latLng.longitude.toStringAsFixed(4)})';
                    }
                    _validationError = null;
                  });
                  unawaited(_refreshRouteEstimate());
                },
                onUseMyLocation: _detectGpsLocation,
              ),
              Builder(
                builder: (context) {
                  final nearest =
                      LocationService.findNearestBranch(_deliveryCoords);
                  if (nearest.id == _selectedBranch.id) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: ActionChip(
                        avatar: const Icon(
                          Icons.near_me_outlined,
                          size: 16,
                          color: AppColors.crema,
                        ),
                        label: Text(
                          'Switch to nearest: ${nearest.name.replaceFirst('CafeGO ', '')}',
                          style: GoogleFonts.figtree(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: () {
                          setState(() => _selectedBranch = nearest);
                          unawaited(_refreshRouteEstimate());
                        },
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: _deliveryQuickNotes.map((quick) {
                  final isCall = quick == 'Call upon arrival';
                  return ActionChip(
                    avatar: Icon(
                      isCall
                          ? Icons.phone_in_talk_rounded
                          : Icons.add_comment_outlined,
                      size: 14,
                    ),
                    label: Text(
                      quick,
                      style: GoogleFonts.figtree(fontSize: 11.5),
                    ),
                    onPressed: () {
                      if (isCall) {
                        _showCallUponArrivalCard(
                          customerName: user?.name ?? 'Customer',
                          customerPhone: user?.phone ?? '',
                        );
                        return;
                      }
                      setState(() {
                        if (_orderNote.trim().isEmpty) {
                          _orderNote = quick;
                        } else if (!_orderNote.contains(quick)) {
                          _orderNote = '$_orderNote • $quick';
                        }
                      });
                    },
                  );
                }).toList(),
              ),
              if (_callUponArrivalActive) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.crema),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.phone_in_talk_rounded,
                        size: 18,
                        color: AppColors.crema,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Call Upon Arrival Contact Card',
                              style: GoogleFonts.figtree(
                                fontSize: 13,
                                fontWeight: FontWeight.w700,
                                color: inkCol,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              'Name: ${user?.name ?? 'Customer'}',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                color: inkCol,
                              ),
                            ),
                            Text(
                              'Address: ${_addressController.text.trim().isNotEmpty ? _addressController.text.trim() : 'Pinned Cebu Location'}',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                color: muteCol,
                              ),
                            ),
                            Text(
                              'Phone: ${(user?.phone ?? '').trim().isNotEmpty ? _formatPhDisplay(user!.phone) : 'Not provided'}',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                color: inkCol,
                              ),
                            ),
                            if (_arrivalBackupPhone.isNotEmpty)
                              Text(
                                'Backup Phone: $_arrivalBackupPhone',
                                style: GoogleFonts.figtree(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.crema,
                                ),
                              ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () => _showCallUponArrivalCard(
                          customerName: user?.name ?? 'Customer',
                          customerPhone: user?.phone ?? '',
                        ),
                        child: const Text('Edit'),
                      ),
                    ],
                  ),
                ),
              ],
            ],
            const SizedBox(height: 14),
            // Payment Info & Online Selector Card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: lineCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          'Payment Method',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.figtree(
                            fontSize: 15,
                            color: muteCol,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          paymentLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.right,
                          style: GoogleFonts.figtree(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: inkCol,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: availablePaymentMethods.map((method) {
                      final isCashDisabledForPickup =
                          _selectedType != OrderType.delivery &&
                              method == PaymentMethod.cash;
                      final isSelected =
                          !isCashDisabledForPickup && paymentMethod == method;
                      final icon = isCashDisabledForPickup
                          ? Icons.block_rounded
                          : switch (method) {
                              PaymentMethod.cash => Icons.payments_outlined,
                              PaymentMethod.gcash =>
                                Icons.account_balance_wallet_rounded,
                              PaymentMethod.maya => Icons.qr_code_scanner_rounded,
                              _ => Icons.credit_card_rounded,
                            };
                      return ChoiceChip(
                        avatar: Icon(
                          icon,
                          size: 16,
                          color: isCashDisabledForPickup
                              ? muteCol
                              : isSelected
                                  ? cardBg
                                  : AppColors.crema,
                        ),
                        label: Text(
                          isCashDisabledForPickup
                              ? 'Cash (Online payment required)'
                              : method.label,
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isCashDisabledForPickup
                                ? muteCol
                                : isSelected
                                    ? cardBg
                                    : inkCol,
                          ),
                        ),
                        selected: isSelected,
                        selectedColor: inkCol,
                        backgroundColor: cardBg,
                        disabledColor: cardBg.withValues(alpha: 0.55),
                        onSelected: isCashDisabledForPickup
                            ? null
                            : (_) => setState(() => _selectedPayment = method),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _selectedType != OrderType.delivery
                        ? 'Cash payment is disabled for in-store pickup and dine-in orders. Instant sandbox authorization via ${paymentMethod.label}.'
                        : paymentMethod.isOnlinePayment
                            ? 'Sandbox payment authorization via ${paymentMethod.label}. Kitchen starts preparing immediately once paid.'
                            : 'Cash will be collected upon delivery.',
                    style: GoogleFonts.figtree(
                      fontSize: 11.5,
                      color: muteCol,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),

            // Loyalty Stamp Redemption Card
            if (user != null) ...[
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: lineCol),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'CafeGO Comfort Club (${user.stamps}/8 Stamps)',
                            style: GoogleFonts.figtree(
                              fontSize: 14,
                              fontWeight: FontWeight.w700,
                              color: inkCol,
                            ),
                          ),
                          Text(
                            canRedeem
                                ? 'Redeem Free Drink Reward (-${peso(kLoyaltyRewardDiscount)})'
                                : 'Earn 1 stamp once this order is completed!',
                            style: GoogleFonts.figtree(
                              fontSize: 12,
                              color: muteCol,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (canRedeem)
                      Switch(
                        value: _applyLoyaltyDiscount,
                        onChanged: (val) =>
                            setState(() => _applyLoyaltyDiscount = val),
                      ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 12),
            // Order Note Trigger Button
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _promptOrderNote,
                icon: Icon(
                  _orderNote.isEmpty
                      ? Icons.note_add_outlined
                      : Icons.edit_note_rounded,
                  size: 18,
                  color: inkCol,
                ),
                label: Text(
                  _orderNote.isEmpty
                      ? 'Add order note'
                      : 'Note: $_orderNote',
                  style: GoogleFonts.figtree(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: inkCol,
                  ),
                ),
              ),
            ),

            const SizedBox(height: 8),
            // Order Summary Card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: cardBg,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: lineCol),
              ),
              child: Column(
                children: [
                  ...cart.lines.map(
                    (line) => Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Text(
                              line.name,
                              style: GoogleFonts.figtree(
                                fontSize: 14,
                                color: inkCol,
                              ),
                            ),
                          ),
                          Text(
                            peso(line.lineTotal),
                            style: GoogleFonts.figtree(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: inkCol,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Divider(color: lineCol),
                  const SizedBox(height: 6),
                  if (_selectedType == OrderType.delivery || discount > 0) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Subtotal',
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            color: muteCol,
                          ),
                        ),
                        Text(
                          peso(subtotal),
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            color: inkCol,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ],
                  if (_selectedType == OrderType.delivery) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Delivery (${checkoutEta.distanceKm.toStringAsFixed(1)} km)',
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            color: muteCol,
                          ),
                        ),
                        Text(
                          deliveryFee == 0 ? 'FREE' : peso(deliveryFee),
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: deliveryFee == 0 ? AppColors.ok : inkCol,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Estimated Delivery',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.figtree(
                              fontSize: 13.5,
                              color: muteCol,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            '${checkoutEta.headline} (~${DateFormat('h:mm a').format(checkoutEta.estimatedArrivalAt)})',
                            key: const Key('checkout_eta_value'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: GoogleFonts.figtree(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: inkCol,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ] else ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Flexible(
                          child: Text(
                            'Estimated Prep Time',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.figtree(
                              fontSize: 13.5,
                              color: muteCol,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            checkoutEta.headline,
                            key: const Key('checkout_eta_value'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            textAlign: TextAlign.right,
                            style: GoogleFonts.figtree(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: inkCol,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ],
                  if (discount > 0) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Loyalty Discount',
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            color: AppColors.ok,
                          ),
                        ),
                        Text(
                          '- ${peso(discount)}',
                          style: GoogleFonts.figtree(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: AppColors.ok,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ],
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Total',
                        style: GoogleFonts.figtree(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: inkCol,
                        ),
                      ),
                      Text(
                        peso(grandTotal),
                        style: GoogleFonts.figtree(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: inkCol,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_validationError != null) ...[
              const SizedBox(height: 10),
              Text(
                _validationError!,
                style: GoogleFonts.figtree(
                  color: AppColors.bad,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
            const SizedBox(height: 18),
            BrandButton(
              label: 'Place order',
              trailing: peso(grandTotal),
              isLoading: ordersState.isPlacingOrder,
              onPressed: (canPlace &&
                      !_isSubmittingOrder &&
                      !ordersState.isPlacingOrder)
                  ? _handlePlaceOrder
                  : null,
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }
}

class _OrderTypeSegment extends StatelessWidget {
  const _OrderTypeSegment({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final cardBg = isDark ? AppColors.cardDark : AppColors.cardLight;

    return Expanded(
      child: Material(
        color: isSelected ? inkCol : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            child: Text(
              label,
              style: GoogleFonts.figtree(
                fontSize: 14,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                color: isSelected ? cardBg : inkCol,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
