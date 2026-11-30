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
import 'package:orderacoffee/frontend/widgets/brand_button.dart';
import 'package:orderacoffee/frontend/widgets/ghost_button.dart';

/// Shared Stripe PaymentIntent sheet used by CheckoutScreen and OrderTrackingScreen.
///
/// Renders Stripe.js Payment Element on Web, `flutter_stripe` PaymentSheet on Mobile,
/// and a Sandbox Card authorization flow when live Stripe keys are not configured.
Future<bool> showStripePaymentSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String orderId,
  required StripePaymentIntentResult initialIntent,
  required double amount,
}) async {
  final cardNameCtrl =
      TextEditingController(text: ref.read(authProvider).profile?.name ?? '');
  final cardNumCtrl = TextEditingController();
  final cardExpCtrl = TextEditingController();
  final cardCvcCtrl = TextEditingController();
  final pubKeyCtrl =
      TextEditingController(text: StripeConfig.effectivePublicKey);
  final secKeyCtrl =
      TextEditingController(text: StripeConfig.effectiveSecretKey);

  StripePaymentIntentResult activeIntent = initialIntent;
  bool isAuthorizing = false;
  bool showApiKeyBox = false;
  String? gatewayError = initialIntent.apiError;
  bool completed = false;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      return StatefulBuilder(
        builder: (ctx, setSheetState) {
          final theme = Theme.of(ctx);
          final isDark = theme.brightness == Brightness.dark;
          final cardBg = isDark ? AppColors.cardDark : Colors.white;
          final inkCol = isDark ? AppColors.inkDark : AppColors.inkLight;
          final muteCol = isDark ? AppColors.muteDark : AppColors.muteLight;
          final lineCol = isDark ? AppColors.lineDark : AppColors.lineLight;

          final isLiveMode =
              !activeIntent.isSimulated && StripeConfig.isLiveFrontendReady;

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
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  'PaymentIntent: ${activeIntent.id}',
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
                                    ClipboardData(text: activeIntent.id),
                                  );
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Stripe PaymentIntent ID copied!',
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
                    if (isLiveMode) ...[
                      if (StripePaymentBridge.isWebPlatform) ...[
                        StripePaymentBridge.buildWebPaymentElement(
                          publicKey: StripeConfig.effectivePublicKey,
                          clientSecret: activeIntent.clientSecret,
                          onMountError: (err) {
                            if (!ctx.mounted) return;
                            setSheetState(() => gatewayError = err);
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
                    if (!isLiveMode) ...[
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
                                ? 'Hide Stripe API Key Setup'
                                : 'Connect Live Stripe Test Keys',
                            style: GoogleFonts.figtree(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      if (showApiKeyBox) ...[
                        TextField(
                          controller: pubKeyCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Stripe Publishable Key (pk_test_...)',
                            hintText: 'pk_test_...',
                            prefixIcon: Icon(Icons.public_rounded),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: secKeyCtrl,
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
                          onPressed: isAuthorizing
                              ? null
                              : () async {
                                  final pk = pubKeyCtrl.text.trim();
                                  final sk = secKeyCtrl.text.trim();
                                  if (!pk.startsWith('pk_') ||
                                      !sk.startsWith('sk_')) {
                                    setSheetState(() {
                                      gatewayError =
                                          'Enter valid Stripe keys (pk_test_... and sk_test_...).';
                                    });
                                    return;
                                  }
                                  setSheetState(() {
                                    isAuthorizing = true;
                                    gatewayError = null;
                                  });
                                  await StripeConfig.setRuntimePublicKey(pk);
                                  await StripeConfig.setRuntimeSecretKey(sk);
                                  final order = await ref
                                      .read(orderRepositoryProvider)
                                      .getOrder(orderId);
                                  final refreshed = await ref
                                      .read(ordersProvider.notifier)
                                      .createOrRefreshStripeIntent(order);
                                  if (!ctx.mounted) return;
                                  setSheetState(() {
                                    isAuthorizing = false;
                                    activeIntent = refreshed;
                                    gatewayError = refreshed.apiError;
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
                        trailing: peso(amount),
                        isLoading: isAuthorizing,
                        onPressed: isAuthorizing
                            ? null
                            : () async {
                                setSheetState(() {
                                  isAuthorizing = true;
                                  gatewayError = null;
                                });
                                final result =
                                    await StripePaymentBridge.confirmPayment(
                                  publicKey: StripeConfig.effectivePublicKey,
                                  clientSecret: activeIntent.clientSecret,
                                  isDark: isDark,
                                );
                                if (!ctx.mounted) return;
                                if (result.succeeded) {
                                  await ref
                                      .read(ordersProvider.notifier)
                                      .completeStripePayment(
                                        orderId,
                                        paymentIntentId:
                                            result.paymentIntentId ??
                                                activeIntent.id,
                                        paymentMethodId: result.paymentMethodId,
                                      );
                                  completed = true;
                                  if (ctx.mounted) Navigator.of(ctx).pop();
                                } else {
                                  if (!result.cancelled) {
                                    await ref
                                        .read(ordersProvider.notifier)
                                        .failStripePayment(
                                          orderId,
                                          reason: result.errorMessage,
                                        );
                                  }
                                  if (!ctx.mounted) return;
                                  setSheetState(() {
                                    isAuthorizing = false;
                                    gatewayError = result.errorMessage ??
                                        'Payment was not completed.';
                                  });
                                }
                              },
                      ),
                      const SizedBox(height: 8),
                      GhostButton(
                        label: 'Verify Stripe Payment Status',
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
                                    .verifyStripePayment(
                                      orderId,
                                      activeIntent.id,
                                    );
                                if (!ctx.mounted) return;
                                setSheetState(() => isAuthorizing = false);
                                if (status == PaymentStatus.paid) {
                                  completed = true;
                                  Navigator.of(ctx).pop();
                                } else {
                                  setSheetState(() {
                                    gatewayError =
                                        'Payment still ${status.name}. Complete the card form above.';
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
                                final digits = cardNumCtrl.text
                                    .replaceAll(RegExp(r'\D'), '');
                                if (digits.isNotEmpty && digits.length < 12) {
                                  setSheetState(() {
                                    gatewayError =
                                        'Enter a valid card number or leave blank for sandbox test.';
                                  });
                                  return;
                                }
                                setSheetState(() => isAuthorizing = true);
                                await ref
                                    .read(ordersProvider.notifier)
                                    .completeStripePayment(
                                      orderId,
                                      paymentIntentId: activeIntent.id,
                                    );
                                completed = true;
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
    StripePaymentBridge.disposeWebSession(activeIntent.clientSecret);
    cardNameCtrl.dispose();
    cardNumCtrl.dispose();
    cardExpCtrl.dispose();
    cardCvcCtrl.dispose();
    pubKeyCtrl.dispose();
    secKeyCtrl.dispose();
  });

  return completed;
}
