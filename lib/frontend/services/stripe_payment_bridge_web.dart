import 'dart:convert';
import 'dart:js_interop';
import 'package:flutter/material.dart';
import 'stripe_payment_bridge_types.dart';

@JS('cafeGoStripeMount')
external String _jsMountStripeElement(
  JSAny container,
  String publicKey,
  String clientSecret,
);

@JS('cafeGoStripeConfirm')
external JSPromise<JSString> _jsConfirmStripePayment(String clientSecret);

@JS('cafeGoStripeUnmount')
external void _jsUnmountStripeElement(String clientSecret);

/// Web implementation using Stripe.js Payment Element mounted via HtmlElementView.
class StripePaymentBridge {
  StripePaymentBridge._();

  static bool get isWebPlatform => true;

  static Widget buildWebPaymentElement({
    required String publicKey,
    required String clientSecret,
    ValueChanged<String>? onMountError,
  }) {
    return SizedBox(
      width: double.infinity,
      height: 290,
      child: HtmlElementView.fromTagName(
        tagName: 'div',
        onElementCreated: (Object element) {
          final err = _jsMountStripeElement(
            element as JSAny,
            publicKey,
            clientSecret,
          );
          if (err.isNotEmpty && onMountError != null) {
            onMountError(err);
          }
        },
      ),
    );
  }

  static Future<StripeConfirmationResult> confirmPayment({
    required String publicKey,
    required String clientSecret,
    String merchantDisplayName = 'CafeGO',
    bool isDark = false,
  }) async {
    try {
      final raw = (await _jsConfirmStripePayment(clientSecret).toDart).toDart;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return StripeConfirmationResult(
        succeeded: decoded['succeeded'] as bool? ?? false,
        cancelled: decoded['cancelled'] as bool? ?? false,
        paymentIntentId: decoded['paymentIntentId'] as String?,
        paymentMethodId: decoded['paymentMethodId'] as String?,
        status: decoded['status'] as String?,
        errorMessage: decoded['errorMessage'] as String?,
      );
    } catch (e) {
      return StripeConfirmationResult(
        succeeded: false,
        errorMessage: 'Stripe.js confirmation failed: $e',
      );
    }
  }

  static void disposeWebSession(String clientSecret) {
    try {
      _jsUnmountStripeElement(clientSecret);
    } catch (_) {}
  }
}
