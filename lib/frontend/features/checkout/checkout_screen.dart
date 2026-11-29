import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:latlong2/latlong.dart';
import 'package:qr_flutter/qr_flutter.dart';

import 'package:orderacoffee/core/url_opener.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import '../auth/auth_provider.dart';
import '../cart/cart_provider.dart';
import '../orders/orders_provider.dart';

class CheckoutScreen extends ConsumerStatefulWidget {
  const CheckoutScreen({super.key});

  @override
  ConsumerState<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends ConsumerState<CheckoutScreen> {
  static const List<String> _pickupSlots = [
    'ASAP (10–15 mins)',
    'In 20 mins',
    'In 30 mins',
    'In 45 mins',
  ];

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
  String _selectedPickupTime = 'ASAP (10–15 mins)';
  String _selectedTable = 'Open Seating';
  String _selectedServeware = 'For Here (Mug / Glass)';
  bool _applyLoyaltyDiscount = false;
  String _orderNote = '';
  final _addressController = TextEditingController();
  String _receiptEmail = '';
  bool _callUponArrivalActive = false;
  String _arrivalPrimaryPhone = '';
  String _arrivalBackupPhone = '';
  String? _validationError;

  @override
  void initState() {
    super.initState();
    unawaited(PayMongoConfig.loadRuntimeKeys());
    final profile = ref.read(authProvider).profile;
    _receiptEmail = profile?.email ?? '';
    _arrivalPrimaryPhone = profile?.phone ?? '';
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
    if (_selectedType == OrderType.pickup) {
      if (_selectedPayment != null && _selectedPayment!.isPayMongo) {
        return _selectedPayment!;
      }
      return PaymentMethod.gcash;
    }
    if (_selectedPayment != null) {
      if (_selectedType == OrderType.delivery &&
          _selectedPayment == PaymentMethod.counter) {
        return PaymentMethod.cash;
      }
      if (_selectedType == OrderType.dineIn &&
          _selectedPayment == PaymentMethod.cash) {
        return PaymentMethod.counter;
      }
      return _selectedPayment!;
    }
    return _selectedType == OrderType.delivery
        ? PaymentMethod.cash
        : PaymentMethod.counter;
  }

  bool _isFormValid() {
    if (_selectedType == OrderType.delivery &&
        _addressController.text.trim().isEmpty) {
      return false;
    }
    return true;
  }

  double _computeSubtotal(double cartTotal) => cartTotal;

  double _computeDeliveryFee(double subtotal) {
    if (_selectedType != OrderType.delivery) return 0.0;
    if (subtotal >= kFreeDeliveryThreshold) return 0.0;
    return LocationService.computeDeliveryFeeByDistance(
      _selectedBranch.coordinates,
      _deliveryCoords,
    );
  }

  double _computeDiscount(double subtotal, bool canRedeem) {
    if (!canRedeem || !_applyLoyaltyDiscount) return 0.0;
    return kLoyaltyRewardDiscount > subtotal
        ? subtotal
        : kLoyaltyRewardDiscount;
  }

  Future<void> _detectGpsLocation() async {
    final coords = await const LocationService().getCurrentLocation();
    if (!mounted) return;
    setState(() {
      _deliveryCoords = coords;
      if (_addressController.text.trim().isEmpty) {
        _addressController.text =
            'Pinned Location (${coords.latitude.toStringAsFixed(4)}, ${coords.longitude.toStringAsFixed(4)})';
      }
      _validationError = null;
    });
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

  Future<void> _promptReceiptEmail(String defaultEmail) async {
    final initial =
        _receiptEmail.trim().isNotEmpty ? _receiptEmail.trim() : defaultEmail;
    final controller = TextEditingController(text: initial);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(
            'Receipt Email',
            style: GoogleFonts.figtree(fontWeight: FontWeight.w700),
          ),
          content: TextField(
            controller: controller,
            keyboardType: TextInputType.emailAddress,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'you@example.com',
              prefixIcon: Icon(Icons.mark_email_read_outlined, size: 18),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
              child: const Text('Save Email'),
            ),
          ],
        );
      },
    );

    if (result != null && mounted) {
      setState(() {
        _receiptEmail = result;
      });
    }
  }

  Future<void> _showCallUponArrivalCard({
    required String customerName,
    required String customerPhone,
  }) async {
    final initialPrimary = _arrivalPrimaryPhone.trim().isNotEmpty
        ? _arrivalPrimaryPhone.trim()
        : customerPhone.trim();
    final primaryCtrl = TextEditingController(text: initialPrimary);
    final backupCtrl = TextEditingController(text: _arrivalBackupPhone.trim());

    final addressDisplay = _addressController.text.trim().isNotEmpty
        ? _addressController.text.trim()
        : 'Pinned Cebu Location (${_deliveryCoords.latitude.toStringAsFixed(4)}, ${_deliveryCoords.longitude.toStringAsFixed(4)})';
    final nameDisplay =
        customerName.trim().isNotEmpty ? customerName.trim() : 'Customer';

    final saved =
        await showDialog<({String primary, String backup})>(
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
                TextField(
                  controller: primaryCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: const InputDecoration(
                    labelText: 'Primary Phone Number',
                    hintText: '+63 9XX XXX XXXX',
                    prefixIcon: Icon(Icons.phone_outlined, size: 18),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: backupCtrl,
                  keyboardType: TextInputType.phone,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Extra / Backup Number (If Unreachable)',
                    hintText: 'Alternate mobile or landline',
                    prefixIcon: Icon(Icons.phone_forwarded_outlined, size: 18),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop((
                primary: primaryCtrl.text.trim(),
                backup: backupCtrl.text.trim(),
              )),
              child: const Text('Confirm'),
            ),
          ],
        );
      },
    );

    if (saved != null && mounted) {
      setState(() {
        _callUponArrivalActive = true;
        _arrivalPrimaryPhone = saved.primary;
        _arrivalBackupPhone = saved.backup;

        final parts = _orderNote
            .split(' • ')
            .where((p) =>
                p.trim().isNotEmpty &&
                !p.trim().startsWith('Call upon arrival'))
            .toList();
        final phoneParts = <String>[
          if (saved.primary.isNotEmpty) 'Phone: ${saved.primary}',
          if (saved.backup.isNotEmpty) 'Backup: ${saved.backup}',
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
    if (ref.read(ordersProvider).isPlacingOrder) return;

    if (!_isFormValid()) {
      setState(() {
        _validationError = 'Enter a delivery address to continue.';
      });
      return;
    }

    final cart = ref.read(cartProvider);
    if (cart.lines.isEmpty) return;

    final authState = ref.read(authProvider);
    final user = authState.profile;
    final userId = user?.uid ?? '';
    final userName = user?.name ?? 'Customer';
    final typedEmail = _receiptEmail.trim();
    final userEmail = typedEmail.isNotEmpty ? typedEmail : (user?.email ?? '');

    final canRedeem =
        (user?.stamps ?? 0) >= 8 || authState.activeRewardCode != null;
    final subtotal = _computeSubtotal(cart.total);
    final deliveryFee = _computeDeliveryFee(subtotal);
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
      if (discount > 0 && rewardCode == null && (user?.stamps ?? 0) >= 8) {
        rewardCode = await ref.read(authProvider.notifier).redeemStamps();
        redeemedInThisAttempt = true;
      }

      final allOrdersForTable =
          ref.read(allOrdersStreamProvider).valueOrNull ?? const <Order>[];
      final resolvedTable = _resolveAvailableTable(allOrdersForTable);

      final draft = OrderDraft(
        userId: userId,
        userName: userName,
        userEmail: userEmail,
        items: orderItems,
        type: _selectedType,
        tableNo: _selectedType == OrderType.dineIn ? resolvedTable : null,
        address: _selectedType == OrderType.delivery
            ? _addressController.text.trim()
            : null,
        payment: paymentMethod,
        note: _orderNote,
        subtotal: subtotal,
        deliveryFee: deliveryFee,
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
        pickupTime:
            _selectedType == OrderType.pickup ? _selectedPickupTime : null,
        serveware:
            _selectedType == OrderType.dineIn ? _selectedServeware : null,
      );

      final orderId = await ref.read(ordersProvider.notifier).placeOrder(draft);
      if (discount > 0) {
        ref.read(authProvider.notifier).clearActiveRewardCode();
      }
      ref.read(cartProvider.notifier).clear();

      if (!mounted) return;

      final paymongoSession = ref.read(ordersProvider).lastPaymongoSession;
      if (paymentMethod.isPayMongo && paymongoSession != null) {
        if (!paymongoSession.isSimulated &&
            paymongoSession.checkoutUrl.isNotEmpty) {
          unawaited(openExternalUrl(paymongoSession.checkoutUrl, newTab: true));
        }
        await _showPayMongoAuthorizationSheet(
          orderId: orderId,
          session: paymongoSession,
          paymentMethod: paymentMethod,
          amount: draft.total,
        );
      }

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
        final message = e.toString().contains('permission-denied') ||
                e.toString().contains('PERMISSION_DENIED')
            ? 'Firestore permission denied. Update Firebase Security Rules for orders.'
            : 'Failed to place order: $e';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(message),
            backgroundColor: Colors.redAccent.shade700,
          ),
        );
      }
    }
  }

  Future<void> _showPayMongoAuthorizationSheet({
    required String orderId,
    required PayMongoCheckoutSession session,
    required PaymentMethod paymentMethod,
    required double amount,
  }) async {
    final userPhone = ref.read(authProvider).profile?.phone ?? '';
    final mobileCtrl = TextEditingController(text: userPhone);
    final cardNameCtrl =
        TextEditingController(text: ref.read(authProvider).profile?.name ?? '');
    final cardNumCtrl = TextEditingController();
    final cardExpCtrl = TextEditingController();
    final cardCvcCtrl = TextEditingController();
    final secretKeyCtrl =
        TextEditingController(text: PayMongoConfig.effectiveSecretKey);

    PayMongoCheckoutSession activeSession = session;
    bool isAuthorizing = false;
    bool showApiKeyBox = false;
    String? gatewayError = session.apiError;
    Timer? pollTimer;
    bool isDisposed = false;

    void startPollingIfLive(
      BuildContext sheetCtx,
      void Function(void Function()) setSheetState,
    ) {
      pollTimer?.cancel();
      if (activeSession.isSimulated || !PayMongoConfig.isConfigured) return;
      pollTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (isDisposed || !sheetCtx.mounted) {
          pollTimer?.cancel();
          return;
        }
        final status = await ref
            .read(ordersProvider.notifier)
            .verifyPayMongoPayment(orderId, activeSession.id);
        if (isDisposed || !sheetCtx.mounted) return;
        if (status == PaymentStatus.paid) {
          pollTimer?.cancel();
          Navigator.of(sheetCtx).pop();
        } else if (status == PaymentStatus.failed) {
          setSheetState(() {
            gatewayError = 'PayMongo reported payment failed. Please retry.';
          });
        }
      });
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            if (pollTimer == null &&
                !activeSession.isSimulated &&
                PayMongoConfig.isConfigured) {
              startPollingIfLive(ctx, setSheetState);
            }

            final theme = Theme.of(ctx);
            final isDark = theme.brightness == Brightness.dark;
            final cardBg = isDark ? AppColors.cardDark : Colors.white;
            final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
            final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
            final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;

            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.of(ctx).viewInsets.bottom,
              ),
              child: Container(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                decoration: BoxDecoration(
                  color: cardBg,
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(28)),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.all(8),
                                decoration: BoxDecoration(
                                  color: AppColors.ok.withValues(alpha: 0.14),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: const Icon(
                                  Icons.verified_user_rounded,
                                  color: AppColors.ok,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'PayMongo Checkout',
                                    style: GoogleFonts.figtree(
                                      fontSize: 18,
                                      fontWeight: FontWeight.w800,
                                      color: inkCol,
                                    ),
                                  ),
                                  Text(
                                    activeSession.isSimulated
                                        ? 'Sandbox Gateway (${paymentMethod.label})'
                                        : 'Live PayMongo API (${paymentMethod.label})',
                                    style: GoogleFonts.figtree(
                                      fontSize: 11.5,
                                      color: muteCol,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(ctx).pop(),
                            icon: Icon(Icons.close_rounded, color: muteCol),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: lineCol),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Method',
                                  style: GoogleFonts.figtree(
                                    fontSize: 13,
                                    color: muteCol,
                                  ),
                                ),
                                Text(
                                  paymentMethod.label,
                                  style: GoogleFonts.figtree(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w700,
                                    color: inkCol,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Amount Due',
                                  style: GoogleFonts.figtree(
                                    fontSize: 13,
                                    color: muteCol,
                                  ),
                                ),
                                Text(
                                  peso(amount),
                                  style: GoogleFonts.figtree(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w800,
                                    color: inkCol,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Session: ${activeSession.id}',
                              style: GoogleFonts.figtree(
                                fontSize: 11.5,
                                color: muteCol,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    activeSession.checkoutUrl,
                                    style: GoogleFonts.figtree(
                                      fontSize: 11,
                                      color: muteCol,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Copy Checkout URL',
                                  icon: Icon(
                                    Icons.copy_rounded,
                                    size: 16,
                                    color: muteCol,
                                  ),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 28,
                                    minHeight: 28,
                                  ),
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(
                                        text: activeSession.checkoutUrl,
                                      ),
                                    );
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'PayMongo checkout URL copied!',
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),
                      if (!activeSession.isSimulated) ...[
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.ok.withValues(alpha: 0.10),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: AppColors.ok.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.sync_rounded,
                                color: AppColors.ok,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'Complete payment on the PayMongo page. This screen checks PayMongo automatically every 3 seconds.',
                                  style: GoogleFonts.figtree(
                                    fontSize: 12,
                                    color: inkCol,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 12),
                        Center(
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: lineCol),
                            ),
                            child: QrImageView(
                              data: activeSession.checkoutUrl,
                              version: QrVersions.auto,
                              size: 136,
                            ),
                          ),
                        ),
                      ] else if (paymentMethod == PaymentMethod.card) ...[
                        TextField(
                          controller: cardNameCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Cardholder Name',
                            prefixIcon: Icon(Icons.person_outline_rounded),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: cardNumCtrl,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: 'Card Number (Visa / Mastercard)',
                            hintText: '4242 •••• •••• 4242',
                            prefixIcon: Icon(Icons.credit_card_rounded),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: cardExpCtrl,
                                keyboardType: TextInputType.datetime,
                                decoration: const InputDecoration(
                                  labelText: 'MM/YY',
                                  hintText: '12/28',
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: cardCvcCtrl,
                                keyboardType: TextInputType.number,
                                obscureText: true,
                                decoration: const InputDecoration(
                                  labelText: 'CVC',
                                  hintText: '123',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ] else ...[
                        Center(
                          child: Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: lineCol),
                            ),
                            child: QrImageView(
                              data: activeSession.checkoutUrl,
                              version: QrVersions.auto,
                              size: 136,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        TextField(
                          controller: mobileCtrl,
                          keyboardType: TextInputType.phone,
                          decoration: InputDecoration(
                            labelText: '${paymentMethod.label} Mobile Number',
                            hintText: '+63 9XX XXX XXXX',
                            prefixIcon: const Icon(Icons.phone_android_rounded),
                          ),
                        ),
                      ],
                      if (gatewayError != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          gatewayError!,
                          style: GoogleFonts.figtree(
                            fontSize: 12,
                            color: AppColors.bad,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (activeSession.isSimulated) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            onPressed: () {
                              setSheetState(
                                () => showApiKeyBox = !showApiKeyBox,
                              );
                            },
                            icon: const Icon(Icons.vpn_key_outlined, size: 16),
                            label: Text(
                              showApiKeyBox
                                  ? 'Hide PayMongo API Key Setup'
                                  : 'Connect Live PayMongo Secret Key',
                              style: GoogleFonts.figtree(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                        if (showApiKeyBox) ...[
                          TextField(
                            controller: secretKeyCtrl,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'PayMongo Secret Key (sk_test_ / sk_live_)',
                              hintText: 'sk_test_...',
                              prefixIcon: Icon(Icons.key_rounded),
                            ),
                          ),
                          const SizedBox(height: 8),
                          GhostButton(
                            label: 'Save Key & Create Live PayMongo Session',
                            icon: Icons.open_in_new_rounded,
                            onPressed: isAuthorizing
                                ? null
                                : () async {
                                    final key = secretKeyCtrl.text.trim();
                                    if (!key.startsWith('sk_')) {
                                      setSheetState(() {
                                        gatewayError =
                                            'Enter a valid PayMongo secret key starting with sk_test_ or sk_live_.';
                                      });
                                      return;
                                    }
                                    setSheetState(() {
                                      isAuthorizing = true;
                                      gatewayError = null;
                                    });
                                    await PayMongoConfig.setRuntimeSecretKey(
                                      key,
                                    );
                                    final order = await ref
                                        .read(orderRepositoryProvider)
                                        .getOrder(orderId);
                                    final refreshed = await ref
                                        .read(ordersProvider.notifier)
                                        .createOrRefreshPayMongoSession(order);
                                    if (!ctx.mounted) return;
                                    setSheetState(() {
                                      isAuthorizing = false;
                                      activeSession = refreshed;
                                      gatewayError = refreshed.apiError;
                                    });
                                    if (!refreshed.isSimulated &&
                                        refreshed.checkoutUrl.isNotEmpty) {
                                      startPollingIfLive(ctx, setSheetState);
                                      await openExternalUrl(
                                        refreshed.checkoutUrl,
                                        newTab: true,
                                      );
                                    }
                                  },
                          ),
                        ],
                      ],
                      const SizedBox(height: 14),
                      if (!activeSession.isSimulated &&
                          PayMongoConfig.isConfigured) ...[
                        BrandButton(
                          label: 'Open PayMongo (${paymentMethod.label})',
                          trailing: peso(amount),
                          onPressed: () {
                            openExternalUrl(
                              activeSession.checkoutUrl,
                              newTab: true,
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        GhostButton(
                          label: 'Verify Live PayMongo Status',
                          icon: Icons.refresh_rounded,
                          onPressed: isAuthorizing
                              ? null
                              : () async {
                                  setSheetState(() {
                                    isAuthorizing = true;
                                    gatewayError = null;
                                  });
                                  final status = await ref
                                      .read(ordersProvider.notifier)
                                      .verifyPayMongoPayment(
                                        orderId,
                                        activeSession.id,
                                      );
                                  if (!ctx.mounted) return;
                                  setSheetState(() => isAuthorizing = false);
                                  if (status == PaymentStatus.paid) {
                                    pollTimer?.cancel();
                                    Navigator.of(ctx).pop();
                                  } else {
                                    setSheetState(() {
                                      gatewayError =
                                          'Payment still ${status.name}. Complete payment in the PayMongo tab.';
                                    });
                                  }
                                },
                        ),
                      ] else ...[
                        BrandButton(
                          label: 'Authorize Payment Now',
                          trailing: peso(amount),
                          isLoading: isAuthorizing,
                          onPressed: isAuthorizing
                              ? null
                              : () async {
                                  if (paymentMethod == PaymentMethod.card &&
                                      cardNumCtrl.text.trim().isNotEmpty &&
                                      cardNumCtrl.text
                                              .replaceAll(RegExp(r'\D'), '')
                                              .length <
                                          12) {
                                    setSheetState(() {
                                      gatewayError =
                                          'Enter a valid card number or leave blank for sandbox test.';
                                    });
                                    return;
                                  }
                                  setSheetState(() => isAuthorizing = true);
                                  await ref
                                      .read(ordersProvider.notifier)
                                      .completePayMongoPayment(orderId);
                                  if (ctx.mounted) Navigator.of(ctx).pop();
                                },
                        ),
                      ],
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: TextButton(
                          onPressed: () => Navigator.of(ctx).pop(),
                          child: Text(
                            'Pay Later / Track Order (Pending)',
                            style: GoogleFonts.figtree(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: muteCol,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      isDisposed = true;
      pollTimer?.cancel();
    });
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
    final canRedeem =
        (user?.stamps ?? 0) >= 8 || authState.activeRewardCode != null;
    final discount = _computeDiscount(subtotal, canRedeem);
    final grandTotal =
        (subtotal + deliveryFee - discount).clamp(0.0, double.infinity);

    final needAddr = _selectedType == OrderType.delivery &&
        _addressController.text.trim().isEmpty;
    final canPlace = !needAddr && cart.lines.isNotEmpty;

    final bgCol = isDark ? AppColors.bgDark : AppColors.bgLight;

    final availablePaymentMethods = _selectedType == OrderType.delivery
        ? const [
            PaymentMethod.cash,
            PaymentMethod.gcash,
            PaymentMethod.maya,
            PaymentMethod.card,
          ]
        : const [
            PaymentMethod.counter,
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
                    isSelected: _selectedType == OrderType.pickup,
                    onTap: () => setState(() {
                      _selectedType = OrderType.pickup;
                      _validationError = null;
                    }),
                  ),
                  _OrderTypeSegment(
                    label: 'Dine-in',
                    isSelected: _selectedType == OrderType.dineIn,
                    onTap: () => setState(() {
                      _selectedType = OrderType.dineIn;
                      _validationError = null;
                    }),
                  ),
                  _OrderTypeSegment(
                    label: 'Delivery',
                    isSelected: _selectedType == OrderType.delivery,
                    onTap: () => setState(() {
                      _selectedType = OrderType.delivery;
                      _validationError = null;
                    }),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 14),
            // CafeGO Branch Selector
            Text(
              'Select CafeGO Branch',
              style: GoogleFonts.figtree(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: muteCol,
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              height: 38,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: kCafeBranches.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final branch = kCafeBranches[index];
                  final isSelected = branch.id == _selectedBranch.id;
                  return ChoiceChip(
                    label: Text(
                      branch.name.replaceFirst('CafeGO ', ''),
                      style: GoogleFonts.figtree(
                        fontSize: 12.5,
                        fontWeight:
                            isSelected ? FontWeight.w700 : FontWeight.w500,
                        color: isSelected ? cardBg : inkCol,
                      ),
                    ),
                    selected: isSelected,
                    selectedColor: inkCol,
                    backgroundColor: cardBg,
                    onSelected: (_) =>
                        setState(() => _selectedBranch = branch),
                  );
                },
              ),
            ),

            // Conditional Inputs by OrderType (Pickup / Dine-in / Delivery)
            if (_selectedType == OrderType.pickup) ...[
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
                        const Icon(
                          Icons.store_mall_directory_outlined,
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
                    const SizedBox(height: 12),
                    Text(
                      'Pickup Time',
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
                      children: _pickupSlots.map((slot) {
                        final isSel = _selectedPickupTime == slot;
                        return ChoiceChip(
                          label: Text(
                            slot,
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
                              setState(() => _selectedPickupTime = slot),
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ],
            if (_selectedType == OrderType.dineIn) ...[
              const SizedBox(height: 12),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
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
                        const Icon(
                          Icons.table_restaurant_outlined,
                          size: 22,
                          color: AppColors.crema,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Dine-in Service',
                                style: GoogleFonts.figtree(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: inkCol,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Grab any comfortable seat. Your order will be served to you or your number will be called.',
                                style: GoogleFonts.figtree(
                                  fontSize: 12,
                                  color: muteCol,
                                  height: 1.3,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Select Table / Seating Area',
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
                        color: bgCol,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: lineCol),
                      ),
                      child: DropdownButtonHideUnderline(
                        child: DropdownButton<String>(
                          value: effectiveTable,
                          isExpanded: true,
                          dropdownColor: cardBg,
                          iconEnabledColor: inkCol,
                          items: _tableOptions.map((table) {
                            final occupied =
                                OrderRepository.isTableOccupiedForBranch(
                              _selectedBranch.id,
                              table,
                              allOrders,
                            );
                            return DropdownMenuItem<String>(
                              value: table,
                              enabled: !occupied,
                              child: Row(
                                children: [
                                  Icon(
                                    occupied
                                        ? Icons.lock_outline_rounded
                                        : Icons.event_seat_rounded,
                                    size: 16,
                                    color:
                                        occupied ? AppColors.bad : AppColors.ok,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      occupied
                                          ? '$table — Occupied / Reserved'
                                          : '$table • Available',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13,
                                        fontWeight: occupied
                                            ? FontWeight.w500
                                            : FontWeight.w600,
                                        color:
                                            occupied ? AppColors.bad : inkCol,
                                      ),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ],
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
                    const SizedBox(height: 10),
                    Text(
                      'Serveware Preference',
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
                      children: _servewareOptions.map((ware) {
                        final isSel = _selectedServeware == ware;
                        return ChoiceChip(
                          label: Text(
                            ware,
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
                              setState(() => _selectedServeware = ware),
                        );
                      }).toList(),
                    ),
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
                          }
                          _validationError = null;
                        });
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
                onChanged: (_) => setState(() => _validationError = null),
                decoration: const InputDecoration(
                  hintText: 'Delivery address (Street, Barangay, Cebu City)',
                  prefixIcon: Icon(Icons.location_on_outlined, size: 20),
                ),
              ),
              const SizedBox(height: 12),
              LiveOrderMap(
                height: 200,
                branchLocation: _selectedBranch.coordinates,
                branchName: _selectedBranch.name,
                customerLocation: _deliveryCoords,
                onLocationPicked: (latLng) {
                  setState(() {
                    _deliveryCoords = latLng;
                    if (_addressController.text.trim().isEmpty) {
                      _addressController.text =
                          'Pinned (${latLng.latitude.toStringAsFixed(4)}, ${latLng.longitude.toStringAsFixed(4)})';
                    }
                    _validationError = null;
                  });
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
                        onPressed: () =>
                            setState(() => _selectedBranch = nearest),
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
                              'Phone: ${_arrivalPrimaryPhone.isNotEmpty ? _arrivalPrimaryPhone : (user?.phone ?? 'Not provided')}',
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
            // Payment Info & PayMongo Selector Card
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
                      Text(
                        'Payment Method',
                        style: GoogleFonts.figtree(
                          fontSize: 15,
                          color: muteCol,
                        ),
                      ),
                      Text(
                        paymentLabel,
                        style: GoogleFonts.figtree(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          color: inkCol,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: availablePaymentMethods.map((method) {
                      final isPickupCounterDisabled =
                          _selectedType == OrderType.pickup &&
                              method == PaymentMethod.counter;
                      final isSelected =
                          !isPickupCounterDisabled && paymentMethod == method;
                      final icon = isPickupCounterDisabled
                          ? Icons.block_rounded
                          : switch (method) {
                              PaymentMethod.cash => Icons.payments_outlined,
                              PaymentMethod.counter =>
                                Icons.point_of_sale_rounded,
                              PaymentMethod.gcash =>
                                Icons.account_balance_wallet_outlined,
                              PaymentMethod.maya => Icons.qr_code_2_rounded,
                              PaymentMethod.card => Icons.credit_card_rounded,
                            };
                      return ChoiceChip(
                        avatar: Icon(
                          icon,
                          size: 16,
                          color: isPickupCounterDisabled
                              ? muteCol
                              : isSelected
                                  ? cardBg
                                  : AppColors.crema,
                        ),
                        label: Text(
                          isPickupCounterDisabled
                              ? 'Pay at counter (Dine-in only)'
                              : method.isPayMongo
                                  ? '${method.label} (PayMongo)'
                                  : method.label,
                          style: GoogleFonts.figtree(
                            fontSize: 12.5,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isPickupCounterDisabled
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
                        onSelected: isPickupCounterDisabled
                            ? null
                            : (_) => setState(() => _selectedPayment = method),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _selectedType == OrderType.pickup
                        ? 'Pay at counter is disabled for Pickup orders. Instant authorization via PayMongo (${paymentMethod.label}).'
                        : paymentMethod.isPayMongo
                            ? 'Instant payment authorization via PayMongo (${paymentMethod.label}). Kitchen starts preparing immediately once paid.'
                            : 'Order stays in queue until payment is confirmed by cashier/staff before preparation begins.',
                    style: GoogleFonts.figtree(
                      fontSize: 11.5,
                      color: muteCol,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Builder(
                    builder: (context) {
                      final activeReceiptEmail = _receiptEmail.trim().isNotEmpty
                          ? _receiptEmail.trim()
                          : (user?.email ?? '');
                      final hasEmail = activeReceiptEmail.isNotEmpty;
                      return InkWell(
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => _promptReceiptEmail(user?.email ?? ''),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: bgCol,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: lineCol),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.mark_email_read_outlined,
                                size: 18,
                                color: AppColors.crema,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      hasEmail
                                          ? 'Receipt Email: $activeReceiptEmail'
                                          : 'Add Email for Official Receipt',
                                      style: GoogleFonts.figtree(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: inkCol,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'An official digital receipt will be emailed automatically.',
                                      style: GoogleFonts.figtree(
                                        fontSize: 11.5,
                                        color: muteCol,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(
                                    Icons.edit_outlined,
                                    size: 14,
                                    color: AppColors.crema,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    hasEmail ? 'Change' : 'Add',
                                    style: GoogleFonts.figtree(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.crema,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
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
                              '${line.qty}x ${line.name}',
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
                    Builder(
                      builder: (context) {
                        final km = LocationService.computeDistanceKm(
                          _selectedBranch.coordinates,
                          _deliveryCoords,
                        );
                        return Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              'Delivery (${km.toStringAsFixed(1)} km)',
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
                        );
                      },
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
              onPressed: canPlace ? _handlePlaceOrder : null,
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
