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
import 'ghost_button.dart';

/// Opens an interactive Stripe payment modal sheet supporting:
/// - **Live Stripe Test/Production PaymentSheet** (mobile via `flutter_stripe`)
///   or **Stripe.js Payment Element** (web) whenever Stripe keys are set.
/// - **Sandbox Test Card Form** with instant runtime Stripe key configuration.
///
/// Returns `true` only when payment has been authorized/verified, or `false` if
/// the user cancelled or dismissed the sheet.
Future<bool> showStripePaymentSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String orderId,
  required StripePaymentIntentResult initialIntent,
  required double amount,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _StripePaymentSheetBody(
      orderId: orderId,
      initialIntent: initialIntent,
      amount: amount,
    ),
  );

  return result ?? false;
}

class _StripePaymentSheetBody extends ConsumerStatefulWidget {
  const _StripePaymentSheetBody({
    required this.orderId,
    required this.initialIntent,
    required this.amount,
  });

  final String orderId;
  final StripePaymentIntentResult initialIntent;
  final double amount;

  @override
  ConsumerState<_StripePaymentSheetBody> createState() =>
      _StripePaymentSheetBodyState();
}

class _StripePaymentSheetBodyState
    extends ConsumerState<_StripePaymentSheetBody> {
  late final TextEditingController _cardNameCtrl;
  late final TextEditingController _cardNumCtrl;
  late final TextEditingController _cardExpCtrl;
  late final TextEditingController _cardCvcCtrl;
  late final TextEditingController _pubKeyCtrl;
  late final TextEditingController _secKeyCtrl;

  late StripePaymentIntentResult _activeIntent;
  bool _isAuthorizing = false;
  bool _showApiKeyBox = false;
  String? _gatewayError;

  @override
  void initState() {
    super.initState();
    _cardNameCtrl =
        TextEditingController(text: ref.read(authProvider).profile?.name ?? '');
    _cardNumCtrl = TextEditingController();
    _cardExpCtrl = TextEditingController();
    _cardCvcCtrl = TextEditingController();
    _pubKeyCtrl =
        TextEditingController(text: StripeConfig.effectivePublicKey);
    _secKeyCtrl =
        TextEditingController(text: StripeConfig.effectiveSecretKey);
    _activeIntent = widget.initialIntent;
    _gatewayError = widget.initialIntent.apiError;
  }

  @override
  void dispose() {
    StripePaymentBridge.disposeWebSession(_activeIntent.clientSecret);
    _cardNameCtrl.dispose();
    _cardNumCtrl.dispose();
    _cardExpCtrl.dispose();
    _cardCvcCtrl.dispose();
    _pubKeyCtrl.dispose();
    _secKeyCtrl.dispose();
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

    final isLiveMode =
        !_activeIntent.isSimulated && StripeConfig.isLiveFrontendReady;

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
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: AppColors.ok.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(
                          Icons.credit_card_rounded,
                          color: AppColors.ok,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Stripe Payment',
                            style: GoogleFonts.figtree(
                              fontSize: 18,
                              fontWeight: FontWeight.w800,
                              color: inkCol,
                            ),
                          ),
                          Text(
                            isLiveMode
                                ? 'Live Stripe PaymentIntent (Card / Wallets)'
                                : 'Sandbox Gateway (Card Test Mode)',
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
                          PaymentMethod.stripe.label,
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
                            'PaymentIntent: ${_activeIntent.id}',
                            style: GoogleFonts.figtree(
                              fontSize: 11.5,
                              color: muteCol,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        IconButton(
                          tooltip: 'Copy PaymentIntent ID',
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
                              ClipboardData(text: _activeIntent.id),
                            );
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Stripe PaymentIntent ID copied!'),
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
              if (isLiveMode) ...[
                if (StripePaymentBridge.isWebPlatform) ...[
                  StripePaymentBridge.buildWebPaymentElement(
                    publicKey: StripeConfig.effectivePublicKey,
                    clientSecret: _activeIntent.clientSecret,
                    onMountError: (err) {
                      if (!mounted) return;
                      setState(() => _gatewayError = err);
                    },
                  ),
                  const SizedBox(height: 10),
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
                        const Icon(
                          Icons.lock_outline_rounded,
                          color: AppColors.ok,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Tap below to open the secure native Stripe PaymentSheet.',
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
                ],
              ] else ...[
                TextField(
                  controller: _cardNameCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Cardholder Name',
                    prefixIcon: Icon(Icons.person_outline_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _cardNumCtrl,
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
                        controller: _cardExpCtrl,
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
                        controller: _cardCvcCtrl,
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
              if (!isLiveMode) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: () {
                      setState(() => _showApiKeyBox = !_showApiKeyBox);
                    },
                    icon: const Icon(Icons.vpn_key_outlined, size: 16),
                    label: Text(
                      _showApiKeyBox
                          ? 'Hide Stripe API Key Setup'
                          : 'Connect Live Stripe Test Keys',
                      style: GoogleFonts.figtree(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                if (_showApiKeyBox) ...[
                  TextField(
                    controller: _pubKeyCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Stripe Publishable Key (pk_test_...)',
                      hintText: 'pk_test_...',
                      prefixIcon: Icon(Icons.public_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _secKeyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: 'Stripe Secret Key (sk_test_...)',
                      hintText: 'sk_test_...',
                      prefixIcon: Icon(Icons.key_rounded),
                    ),
                  ),
                  const SizedBox(height: 8),
                  GhostButton(
                    label: 'Save Keys & Load Stripe Payment Element',
                    icon: Icons.lock_open_rounded,
                    onPressed: _isAuthorizing
                        ? null
                        : () async {
                            final pk = _pubKeyCtrl.text.trim();
                            final sk = _secKeyCtrl.text.trim();
                            if (!pk.startsWith('pk_') || !sk.startsWith('sk_')) {
                              setState(() {
                                _gatewayError =
                                    'Enter valid Stripe keys (pk_test_... and sk_test_...).';
                              });
                              return;
                            }
                            setState(() {
                              _isAuthorizing = true;
                              _gatewayError = null;
                            });
                            await StripeConfig.setRuntimePublicKey(pk);
                            await StripeConfig.setRuntimeSecretKey(sk);
                            final order = await ref
                                .read(orderRepositoryProvider)
                                .getOrder(widget.orderId);
                            final refreshed = await ref
                                .read(ordersProvider.notifier)
                                .createOrRefreshStripeIntent(order);
                            if (!mounted) return;
                            setState(() {
                              _isAuthorizing = false;
                              _activeIntent = refreshed;
                              _gatewayError = refreshed.apiError;
                            });
                          },
                  ),
                ],
              ],
              const SizedBox(height: 14),
              if (isLiveMode) ...[
                BrandButton(
                  label: StripePaymentBridge.isWebPlatform
                      ? 'Pay with Stripe'
                      : 'Open Stripe Payment Sheet',
                  trailing: peso(widget.amount),
                  isLoading: _isAuthorizing,
                  onPressed: _isAuthorizing
                      ? null
                      : () async {
                          setState(() {
                            _isAuthorizing = true;
                            _gatewayError = null;
                          });
                          final result =
                              await StripePaymentBridge.confirmPayment(
                            publicKey: StripeConfig.effectivePublicKey,
                            clientSecret: _activeIntent.clientSecret,
                            isDark: isDark,
                          );
                          if (!mounted) return;
                          if (result.succeeded) {
                            await ref
                                .read(ordersProvider.notifier)
                                .completeStripePayment(
                                  widget.orderId,
                                  paymentIntentId:
                                      result.paymentIntentId ?? _activeIntent.id,
                                  paymentMethodId: result.paymentMethodId,
                                );
                            if (context.mounted) {
                              Navigator.of(context).pop(true);
                            }
                          } else {
                            if (!result.cancelled) {
                              await ref
                                  .read(ordersProvider.notifier)
                                  .failStripePayment(
                                    widget.orderId,
                                    reason: result.errorMessage,
                                  );
                            }
                            if (!mounted) return;
                            setState(() {
                              _isAuthorizing = false;
                              _gatewayError = result.errorMessage ??
                                  'Payment was not completed.';
                            });
                          }
                        },
                ),
                const SizedBox(height: 8),
                GhostButton(
                  label: 'Verify Stripe Payment Status',
                  icon: Icons.refresh_rounded,
                  onPressed: _isAuthorizing
                      ? null
                      : () async {
                          setState(() {
                            _isAuthorizing = true;
                            _gatewayError = null;
                          });
                          final status = await ref
                              .read(ordersProvider.notifier)
                              .verifyStripePayment(
                                widget.orderId,
                                _activeIntent.id,
                              );
                          if (!context.mounted) return;
                          setState(() => _isAuthorizing = false);
                          if (status == PaymentStatus.paid) {
                            Navigator.of(context).pop(true);
                          } else {
                            setState(() {
                              _gatewayError =
                                  'Payment still ${status.name}. Complete the card form above.';
                            });
                          }
                        },
                ),
              ] else ...[
                BrandButton(
                  label: 'Authorize Payment Now',
                  trailing: peso(widget.amount),
                  isLoading: _isAuthorizing,
                  onPressed: _isAuthorizing
                      ? null
                      : () async {
                          final digits = _cardNumCtrl.text
                              .replaceAll(RegExp(r'\D'), '');
                          if (digits.isNotEmpty && digits.length < 12) {
                            setState(() {
                              _gatewayError =
                                  'Enter a valid card number or leave blank for sandbox test.';
                            });
                            return;
                          }
                          setState(() => _isAuthorizing = true);
                          await ref
                              .read(ordersProvider.notifier)
                              .completeStripePayment(
                                widget.orderId,
                                paymentIntentId: _activeIntent.id,
                              );
                          if (context.mounted) {
                            Navigator.of(context).pop(true);
                          }
                        },
                ),
              ],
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
