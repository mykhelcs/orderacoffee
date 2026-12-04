import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/core/utils.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/services/stripe_payment_bridge.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'brand_button.dart';

/// Formats card expiry digits strictly into `MM/YY` (numeric only).
class _CardExpiryInputFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    final clamped = digits.length > 4 ? digits.substring(0, 4) : digits;
    final formatted = clamped.length > 2
        ? '${clamped.substring(0, 2)}/${clamped.substring(2)}'
        : clamped;
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

bool _passesLuhn(String digits) {
  var sum = 0;
  var alt = false;
  for (var i = digits.length - 1; i >= 0; i--) {
    var n = int.parse(digits[i]);
    if (alt) {
      n *= 2;
      if (n > 9) n -= 9;
    }
    sum += n;
    alt = !alt;
  }
  return sum % 10 == 0;
}

/// Validates Cardholder Name as an alphabetical string and Card Number, Expiry,
/// and CVC as valid integer numeric inputs before sandbox authorization.
String? validateOnlineCardFields({
  required String holderName,
  required String cardNumber,
  required String expiry,
  required String cvc,
}) {
  final cleanName = holderName.trim();
  if (cleanName.isEmpty) return 'Enter cardholder name.';
  if (!RegExp(r"^[a-zA-Z][a-zA-Z\s.\-']+$").hasMatch(cleanName)) {
    return 'Cardholder name must contain letters only (no numbers).';
  }

  final rawNumber = cardNumber.trim();
  if (rawNumber.isEmpty) return 'Enter card number.';
  final compactNumber = rawNumber.replaceAll(' ', '');
  if (!RegExp(r'^\d+$').hasMatch(compactNumber)) {
    return 'Card number must contain numbers only.';
  }
  if (compactNumber.length < 13 || compactNumber.length > 19) {
    return 'Card number must be 13 to 19 digits.';
  }
  if (!_passesLuhn(compactNumber)) {
    return 'Enter a valid card number.';
  }

  final cleanExpiry = expiry.trim();
  if (cleanExpiry.isEmpty) return 'Enter card expiry (MM/YY).';
  final expMatch = RegExp(r'^(\d{2})/(\d{2})$').firstMatch(cleanExpiry);
  if (expMatch == null) {
    return 'Expiry must be numbers in MM/YY format.';
  }
  final month = int.parse(expMatch.group(1)!);
  final year = 2000 + int.parse(expMatch.group(2)!);
  if (month < 1 || month > 12) {
    return 'Enter a valid expiry month (01–12).';
  }
  final now = DateTime.now();
  if (year < now.year || (year == now.year && month < now.month)) {
    return 'This card has expired.';
  }

  final cleanCvc = cvc.trim();
  if (cleanCvc.isEmpty) return 'Enter CVC security code.';
  if (!RegExp(r'^\d{3,4}$').hasMatch(cleanCvc)) {
    return 'CVC must be 3 or 4 numeric digits.';
  }
  return null;
}

/// Opens an interactive sandbox online payment sheet supporting GCash, Maya,
/// and Card without external gateway branding.
///
/// Returns `true` only when payment has been authorized, or `false` if the user
/// cancelled or dismissed the sheet.
Future<bool> showOnlinePaymentSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String orderId,
  required PaymentMethod paymentMethod,
  required String referenceId,
  required double amount,
  StripePaymentIntentResult? initialIntent,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _OnlinePaymentSheetBody(
      orderId: orderId,
      paymentMethod: paymentMethod,
      referenceId: referenceId,
      amount: amount,
      initialIntent: initialIntent,
    ),
  );

  return result ?? false;
}

/// Legacy compatibility wrapper routing Card payment into the sandbox sheet.
Future<bool> showStripePaymentSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String orderId,
  required StripePaymentIntentResult initialIntent,
  required double amount,
}) =>
    showOnlinePaymentSheet(
      context: context,
      ref: ref,
      orderId: orderId,
      paymentMethod: PaymentMethod.card,
      referenceId: initialIntent.id,
      amount: amount,
      initialIntent: initialIntent,
    );

class _OnlinePaymentSheetBody extends ConsumerStatefulWidget {
  const _OnlinePaymentSheetBody({
    required this.orderId,
    required this.paymentMethod,
    required this.referenceId,
    required this.amount,
    this.initialIntent,
  });

  final String orderId;
  final PaymentMethod paymentMethod;
  final String referenceId;
  final double amount;
  final StripePaymentIntentResult? initialIntent;

  @override
  ConsumerState<_OnlinePaymentSheetBody> createState() =>
      _OnlinePaymentSheetBodyState();
}

class _OnlinePaymentSheetBodyState
    extends ConsumerState<_OnlinePaymentSheetBody> {
  late final TextEditingController _cardNameCtrl;
  late final TextEditingController _cardNumCtrl;
  late final TextEditingController _cardExpCtrl;
  late final TextEditingController _cardCvcCtrl;
  late final TextEditingController _walletMobileCtrl;

  bool _isAuthorizing = false;
  String? _gatewayError;

  bool get _isCard =>
      widget.paymentMethod == PaymentMethod.card ||
      widget.paymentMethod == PaymentMethod.stripe;

  bool get _useLiveStripeGateway =>
      _isCard &&
      widget.initialIntent != null &&
      !widget.initialIntent!.isSimulated &&
      StripeConfig.isLiveFrontendReady;

  IconData get _methodIcon => switch (widget.paymentMethod) {
        PaymentMethod.gcash => Icons.account_balance_wallet_rounded,
        PaymentMethod.maya => Icons.qr_code_scanner_rounded,
        _ => Icons.credit_card_rounded,
      };

  @override
  void initState() {
    super.initState();
    final profile = ref.read(authProvider).profile;
    _cardNameCtrl = TextEditingController(text: profile?.name ?? '');
    _cardNumCtrl = TextEditingController();
    _cardExpCtrl = TextEditingController();
    _cardCvcCtrl = TextEditingController();
    _walletMobileCtrl = TextEditingController(text: profile?.phone ?? '');
    _gatewayError = widget.initialIntent?.apiError;
  }

  @override
  void dispose() {
    if (widget.initialIntent != null) {
      StripePaymentBridge.disposeWebSession(widget.initialIntent!.clientSecret);
    }
    _cardNameCtrl.dispose();
    _cardNumCtrl.dispose();
    _cardExpCtrl.dispose();
    _cardCvcCtrl.dispose();
    _walletMobileCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cardBg = isDark ? AppColors.cardDark : Colors.white;
    final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
    final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
    final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;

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
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppColors.ok.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Icon(
                            _methodIcon,
                            color: AppColors.ok,
                            size: 20,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${widget.paymentMethod.label} Payment',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.figtree(
                                  fontSize: 18,
                                  fontWeight: FontWeight.w800,
                                  color: inkCol,
                                ),
                              ),
                              Text(
                                _useLiveStripeGateway
                                    ? 'Secure Card Checkout (Test Mode)'
                                    : 'Sandbox Gateway (Test Mode)',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.figtree(
                                  fontSize: 11.5,
                                  color: muteCol,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Cancel Payment',
                    onPressed: _isAuthorizing
                        ? null
                        : () => Navigator.of(context).pop(false),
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
                          widget.paymentMethod.label,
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
                          peso(widget.amount),
                          style: GoogleFonts.figtree(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: inkCol,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Reference: ${widget.referenceId}',
                            style: GoogleFonts.figtree(
                              fontSize: 11.5,
                              color: muteCol,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy Reference ID',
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
                              ClipboardData(text: widget.referenceId),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Payment reference copied!'),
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
              if (_useLiveStripeGateway && StripePaymentBridge.isWebPlatform) ...[
                StripePaymentBridge.buildWebPaymentElement(
                  publicKey: StripeConfig.effectivePublicKey,
                  clientSecret: widget.initialIntent!.clientSecret,
                  onMountError: (err) {
                    if (mounted) setState(() => _gatewayError = err);
                  },
                ),
                const SizedBox(height: 10),
              ] else if (_useLiveStripeGateway) ...[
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
                        Icons.lock_rounded,
                        color: AppColors.ok,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Card gateway is ready. Tap Authorize Payment Now to open the encrypted Card Payment Sheet.',
                          style: GoogleFonts.figtree(
                            fontSize: 12,
                            color: inkCol,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ] else if (_isCard) ...[
                TextField(
                  controller: _cardNameCtrl,
                  textCapitalization: TextCapitalization.words,
                  keyboardType: TextInputType.name,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r"[a-zA-Z\s.\-']")),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Cardholder Name',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _cardNumCtrl,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(19),
                  ],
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
                        controller: _cardExpCtrl,
                        keyboardType: TextInputType.number,
                        inputFormatters: [_CardExpiryInputFormatter()],
                        decoration: const InputDecoration(
                          labelText: 'MM/YY',
                          hintText: '12/28',
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextField(
                        controller: _cardCvcCtrl,
                        keyboardType: TextInputType.number,
                        obscureText: true,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(4),
                        ],
                        decoration: const InputDecoration(
                          labelText: 'CVC',
                          hintText: '123',
                        ),
                      ),
                    ),
                  ],
                ),
              ] else ...[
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
                      Icon(
                        _methodIcon,
                        color: AppColors.ok,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Sandbox ${widget.paymentMethod.label} wallet enabled. Tap Authorize Payment Now to confirm your test payment immediately.',
                          style: GoogleFonts.figtree(
                            fontSize: 12,
                            color: inkCol,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _walletMobileCtrl,
                  keyboardType: TextInputType.phone,
                  decoration: InputDecoration(
                    labelText: '${widget.paymentMethod.label} Mobile Number (Optional)',
                    hintText: '+63 9XX XXX XXXX',
                    prefixIcon: const Icon(Icons.phone_android_rounded),
                  ),
                ),
              ],
              if (_gatewayError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _gatewayError!,
                  style: GoogleFonts.figtree(
                    fontSize: 12,
                    color: AppColors.bad,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              BrandButton(
                label: 'Authorize Payment Now',
                trailing: peso(widget.amount),
                isLoading: _isAuthorizing,
                onPressed: _isAuthorizing
                    ? null
                    : () async {
                        if (!_useLiveStripeGateway && _isCard) {
                          final validationError = validateOnlineCardFields(
                            holderName: _cardNameCtrl.text,
                            cardNumber: _cardNumCtrl.text,
                            expiry: _cardExpCtrl.text,
                            cvc: _cardCvcCtrl.text,
                          );
                          if (validationError != null) {
                            setState(() => _gatewayError = validationError);
                            return;
                          }
                        }
                        setState(() {
                          _isAuthorizing = true;
                          _gatewayError = null;
                        });
                        try {
                          final notifier = ref.read(ordersProvider.notifier);
                          if (_useLiveStripeGateway) {
                            final confirmRes =
                                await StripePaymentBridge.confirmPayment(
                              publicKey: StripeConfig.effectivePublicKey,
                              clientSecret: widget.initialIntent!.clientSecret,
                              isDark: isDark,
                            );
                            if (!confirmRes.succeeded) {
                              if (!confirmRes.cancelled) {
                                await notifier.failStripePayment(
                                  widget.orderId,
                                  reason: confirmRes.errorMessage,
                                );
                              }
                              if (mounted) {
                                setState(() {
                                  _isAuthorizing = false;
                                  _gatewayError = confirmRes.errorMessage ??
                                      'Card authorization failed.';
                                });
                              }
                              return;
                            }
                            final verified = await notifier.verifyStripePayment(
                              widget.orderId,
                              widget.initialIntent!.id,
                            );
                            if (verified != PaymentStatus.paid) {
                              if (mounted) {
                                setState(() {
                                  _isAuthorizing = false;
                                  _gatewayError =
                                      'Card payment has not been confirmed ($verified).';
                                });
                              }
                              return;
                            }
                          } else if (widget.paymentMethod.isStripe ||
                              widget.initialIntent != null) {
                            await notifier.completeStripePayment(
                              widget.orderId,
                              paymentIntentId: widget.referenceId,
                            );
                          } else {
                            await notifier.completePayMongoPayment(
                              widget.orderId,
                              paymentId:
                                  'sandbox_${widget.paymentMethod.value}_${DateTime.now().millisecondsSinceEpoch}',
                            );
                          }
                          if (context.mounted) {
                            Navigator.of(context).pop(true);
                          }
                        } catch (e) {
                          if (mounted) {
                            setState(() {
                              _isAuthorizing = false;
                              _gatewayError =
                                  'Could not confirm payment: $e';
                            });
                          }
                        }
                      },
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton(
                  key: const Key('cancel_stripe_payment_btn'),
                  onPressed: _isAuthorizing
                      ? null
                      : () => Navigator.of(context).pop(false),
                  child: Text(
                    'Cancel Payment & Return to Checkout',
                    style: GoogleFonts.figtree(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.bad,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
