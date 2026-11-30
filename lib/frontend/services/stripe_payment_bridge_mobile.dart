import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter_stripe/flutter_stripe.dart';
import 'stripe_payment_bridge_types.dart';

/// Mobile / VM implementation using `flutter_stripe` native PaymentSheet.
class StripePaymentBridge {
  StripePaymentBridge._();

  static bool get isWebPlatform => false;

  static bool get _isTestBinding {
    try {
      final bindingName = WidgetsBinding.instance.runtimeType.toString();
      return bindingName.contains('TestWidgetsFlutterBinding') ||
          bindingName.contains('AutomatedTestWidgetsFlutterBinding');
    } catch (_) {
      return true;
    }
  }

  static Widget buildWebPaymentElement({
    required String publicKey,
    required String clientSecret,
    ValueChanged<String>? onMountError,
  }) {
    return const SizedBox.shrink();
  }

  static Future<StripeConfirmationResult> confirmPayment({
    required String publicKey,
    required String clientSecret,
    String merchantDisplayName = 'CafeGO',
    bool isDark = false,
  }) async {
    if (_isTestBinding || !(Platform.isAndroid || Platform.isIOS)) {
      return const StripeConfirmationResult(
        succeeded: false,
        errorMessage:
            'Native Stripe PaymentSheet is available on Android and iOS devices.',
      );
    }

    try {
      Stripe.publishableKey = publicKey;
      await Stripe.instance.applySettings();

      await Stripe.instance.initPaymentSheet(
        paymentSheetParameters: SetupPaymentSheetParameters(
          paymentIntentClientSecret: clientSecret,
          merchantDisplayName: merchantDisplayName,
          style: isDark ? ThemeMode.dark : ThemeMode.light,
        ),
      );

      await Stripe.instance.presentPaymentSheet();

      final intentId = clientSecret.contains('_secret_')
          ? clientSecret.split('_secret_').first
          : null;
      return StripeConfirmationResult(
        succeeded: true,
        paymentIntentId: intentId,
        status: 'succeeded',
      );
    } on StripeException catch (e) {
      if (e.error.code == FailureCode.Canceled) {
        return const StripeConfirmationResult(
          succeeded: false,
          cancelled: true,
          errorMessage: 'Payment sheet closed before completion.',
        );
      }
      return StripeConfirmationResult(
        succeeded: false,
        errorMessage: e.error.localizedMessage ??
            e.error.message ??
            'Stripe payment failed.',
      );
    } catch (e) {
      return StripeConfirmationResult(
        succeeded: false,
        errorMessage: 'Stripe payment error: $e',
      );
    }
  }

  static void disposeWebSession(String clientSecret) {}
}
