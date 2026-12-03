import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/order.dart';

/// Configuration for Stripe API & Webhook integration.
///
/// Inject keys at build/run time via `--dart-define` or `--dart-define-from-file=.env`:
///   flutter run \
///     --dart-define=STRIPE_PUBLIC_KEY=pk_test_xxx \
///     --dart-define=STRIPE_SECRET_KEY=sk_test_xxx
class StripeConfig {
  StripeConfig._();

  static const String publicKey = String.fromEnvironment(
    'STRIPE_PUBLIC_KEY',
    defaultValue: '',
  );

  static const String secretKey = String.fromEnvironment(
    'STRIPE_SECRET_KEY',
    defaultValue: '',
  );

  static const String webhookSecret = String.fromEnvironment(
    'STRIPE_WEBHOOK_SECRET',
    defaultValue: '',
  );

  static const String apiBaseUrl = 'https://api.stripe.com/v1';

  static const String _prefsSecretKey = 'cafego_stripe_secret_key';
  static const String _prefsPublicKey = 'cafego_stripe_public_key';
  static const MethodChannel _platformChannel =
      MethodChannel('orderacoffee/stripe_config');
  static String _runtimeSecretKey = '';
  static String _runtimePublicKey = '';

  static String get effectivePublicKey =>
      _runtimePublicKey.isNotEmpty ? _runtimePublicKey : publicKey;

  static String get effectiveSecretKey =>
      _runtimeSecretKey.isNotEmpty ? _runtimeSecretKey : secretKey;

  static bool get isConfigured => effectiveSecretKey.isNotEmpty;

  static bool get hasPublicKey => effectivePublicKey.isNotEmpty;

  static bool get isLiveFrontendReady => isConfigured && hasPublicKey;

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

  static Future<void> loadRuntimeKeys() async {
    if (!_canUseSharedPreferences) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final s = prefs.getString(_prefsSecretKey) ?? '';
      final p = prefs.getString(_prefsPublicKey) ?? '';
      if (s.isNotEmpty) _runtimeSecretKey = s.trim();
      if (p.isNotEmpty) _runtimePublicKey = p.trim();
    } catch (_) {}
  }

  static Future<void> setRuntimeSecretKey(String key) async {
    _runtimeSecretKey = key.trim();
    if (!_canUseSharedPreferences) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_runtimeSecretKey.isEmpty) {
        await prefs.remove(_prefsSecretKey);
      } else {
        await prefs.setString(_prefsSecretKey, _runtimeSecretKey);
      }
    } catch (_) {}
  }

  static Future<void> setRuntimePublicKey(String key) async {
    _runtimePublicKey = key.trim();
    if (!_canUseSharedPreferences) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_runtimePublicKey.isEmpty) {
        await prefs.remove(_prefsPublicKey);
      } else {
        await prefs.setString(_prefsPublicKey, _runtimePublicKey);
      }
    } catch (_) {}
  }

  static void clearRuntimeKeys() {
    _runtimeSecretKey = '';
    _runtimePublicKey = '';
  }

  /// Loads Stripe keys from Android host `BuildConfig` (`.env`) when `--dart-define`
  /// values were not provided, plus any persisted runtime keys.
  static Future<void> loadPlatformDefaults() async {
    await loadRuntimeKeys();
    if (isLiveFrontendReady || kIsWeb) return;
    if (defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final raw = await _platformChannel.invokeMapMethod<String, dynamic>(
        'getStripeConfig',
      );
      if (raw == null) return;
      final pk = (raw['publicKey'] as String? ?? '').trim();
      final sk = (raw['secretKey'] as String? ?? '').trim();
      if (_runtimePublicKey.isEmpty && publicKey.isEmpty && pk.isNotEmpty) {
        _runtimePublicKey = pk;
      }
      if (_runtimeSecretKey.isEmpty && secretKey.isEmpty && sk.isNotEmpty) {
        _runtimeSecretKey = sk;
      }
    } catch (_) {
      // Safe no-op in widget/unit tests or unsupported hosts.
    }
  }
}

class StripeRefundResult {
  const StripeRefundResult({
    required this.succeeded,
    this.refundId,
    this.status = 'succeeded',
    this.failureReason,
    this.isSimulated = false,
  });

  final bool succeeded;
  final String? refundId;
  final String status;
  final String? failureReason;
  final bool isSimulated;
}

class StripePaymentIntentResult {
  const StripePaymentIntentResult({
    required this.id,
    required this.clientSecret,
    required this.orderId,
    required this.amountCentavos,
    this.currency = 'php',
    this.status = 'requires_payment_method',
    this.paymentMethodId,
    this.paymentId,
    this.failureReason,
    this.isSimulated = false,
    this.apiError,
  });

  final String id;
  final String clientSecret;
  final String orderId;
  final int amountCentavos;
  final String currency;
  final String status;
  final String? paymentMethodId;
  final String? paymentId;
  final String? failureReason;
  final bool isSimulated;
  final String? apiError;
}

class StripePaymentStatusCheck {
  const StripePaymentStatusCheck({
    required this.paymentStatus,
    this.rawStatus = 'unknown',
    this.paymentId,
    this.paymentMethodId,
    this.failureReason,
  });

  final PaymentStatus paymentStatus;
  final String rawStatus;
  final String? paymentId;
  final String? paymentMethodId;
  final String? failureReason;
}

class StripeWebhookEvent {
  const StripeWebhookEvent({
    required this.eventId,
    required this.eventType,
    required this.orderId,
    required this.paymentStatus,
    this.paymentIntentId,
    this.paymentId,
    this.paymentMethodId,
    this.failureReason,
  });

  final String eventId;
  final String eventType;
  final String orderId;
  final PaymentStatus paymentStatus;
  final String? paymentIntentId;
  final String? paymentId;
  final String? paymentMethodId;
  final String? failureReason;
}

/// Service for creating/verifying Stripe PaymentIntents and parsing Stripe Webhooks.
class StripeService {
  StripeService({http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  /// Builds form-urlencoded parameters for `POST /v1/payment_intents`.
  Map<String, String> buildPaymentIntentFormParams({
    required String orderId,
    required OrderDraft draft,
  }) {
    final totalCentavos = (draft.total * 100).round();
    final cleanEmail = draft.userEmail?.trim() ?? '';
    final itemSummary = draft.items.isEmpty
        ? 'Order items'
        : draft.items.map((i) => '${i.qty}x ${i.name}').join(', ');

    final params = <String, String>{
      'amount': '$totalCentavos',
      'currency': 'php',
      'automatic_payment_methods[enabled]': 'true',
      'description': 'CafeGO Order $orderId (${draft.type.value}) - $itemSummary',
      'metadata[orderId]': orderId,
      'metadata[userId]': draft.userId,
      'metadata[userName]': draft.userName,
      'metadata[orderType]': draft.type.value,
    };

    if (cleanEmail.contains('@')) {
      params['receipt_email'] = cleanEmail;
    }

    return params;
  }

  String? _extractApiError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final err = decoded['error'] as Map<String, dynamic>?;
      final message = err?['message'] as String?;
      if (message != null && message.isNotEmpty) return message;
    } catch (_) {}
    return 'Stripe API error ($statusCode)';
  }

  /// Creates a Stripe PaymentIntent via `POST /v1/payment_intents` when
  /// [StripeConfig.secretKey] is configured, or returns a sandbox intent otherwise.
  Future<StripePaymentIntentResult> createPaymentIntent({
    required String orderId,
    required OrderDraft draft,
  }) async {
    final params = buildPaymentIntentFormParams(orderId: orderId, draft: draft);
    final amountCentavos = (draft.total * 100).round();
    String? apiError;

    if (StripeConfig.isConfigured) {
      try {
        final response = await _httpClient.post(
          Uri.parse('${StripeConfig.apiBaseUrl}/payment_intents'),
          headers: {
            'Authorization': 'Bearer ${StripeConfig.effectiveSecretKey}',
            'Content-Type': 'application/x-www-form-urlencoded',
            'Accept': 'application/json',
            'Idempotency-Key': 'cafego_pi_$orderId',
          },
          body: Uri(queryParameters: params).query,
        );

        if (response.statusCode >= 200 && response.statusCode < 300) {
          final decoded = jsonDecode(response.body) as Map<String, dynamic>;
          final intentId = decoded['id'] as String? ?? '';
          final clientSecret = decoded['client_secret'] as String? ?? '';
          if (intentId.isNotEmpty && clientSecret.isNotEmpty) {
            return StripePaymentIntentResult(
              id: intentId,
              clientSecret: clientSecret,
              orderId: orderId,
              amountCentavos:
                  (decoded['amount'] as num?)?.toInt() ?? amountCentavos,
              currency: decoded['currency'] as String? ?? 'php',
              status: decoded['status'] as String? ?? 'requires_payment_method',
              paymentMethodId: decoded['payment_method'] as String?,
              paymentId: decoded['latest_charge'] as String?,
              isSimulated: false,
            );
          }
          apiError = 'Stripe PaymentIntent response missing client_secret';
        } else {
          apiError = _extractApiError(response.body, response.statusCode);
          debugPrint(
              '[Stripe] PaymentIntent API returned ${response.statusCode}: ${response.body}');
        }
      } catch (e) {
        apiError = 'Network error contacting Stripe: $e';
        debugPrint('[Stripe] Network error creating PaymentIntent: $e');
      }
    }

    final cleanId = orderId.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final suffix = DateTime.now().millisecondsSinceEpoch % 10000;
    final intentId = 'pi_test_${cleanId}_$suffix';
    return StripePaymentIntentResult(
      id: intentId,
      clientSecret: '${intentId}_secret_sandbox',
      orderId: orderId,
      amountCentavos: amountCentavos,
      currency: 'php',
      status: 'requires_payment_method',
      isSimulated: true,
      apiError: apiError,
    );
  }

  /// Queries `GET /v1/payment_intents/{id}` and maps the Stripe status to [PaymentStatus].
  Future<StripePaymentStatusCheck> retrievePaymentIntentStatus(
    String paymentIntentId,
  ) async {
    if (!StripeConfig.isConfigured ||
        paymentIntentId.isEmpty ||
        paymentIntentId.startsWith('pi_test_')) {
      return const StripePaymentStatusCheck(
        paymentStatus: PaymentStatus.pending,
        rawStatus: 'requires_payment_method',
      );
    }

    try {
      final response = await _httpClient.get(
        Uri.parse('${StripeConfig.apiBaseUrl}/payment_intents/$paymentIntentId'),
        headers: {
          'Authorization': 'Bearer ${StripeConfig.effectiveSecretKey}',
          'Accept': 'application/json',
        },
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final rawStatus = (decoded['status'] as String? ?? '').toLowerCase();
        final lastError = decoded['last_payment_error'] as Map<String, dynamic>?;
        final failureReason = lastError?['message'] as String?;
        final paymentId = decoded['latest_charge'] as String?;
        final paymentMethodId = decoded['payment_method'] as String?;

        final mapped = switch (rawStatus) {
          'succeeded' => PaymentStatus.paid,
          'canceled' => PaymentStatus.failed,
          'requires_payment_method' when failureReason != null =>
            PaymentStatus.failed,
          _ => PaymentStatus.pending,
        };

        return StripePaymentStatusCheck(
          paymentStatus: mapped,
          rawStatus: rawStatus,
          paymentId: paymentId,
          paymentMethodId: paymentMethodId,
          failureReason: failureReason,
        );
      }
    } catch (e) {
      debugPrint('[Stripe] Failed to retrieve PaymentIntent status: $e');
    }

    return const StripePaymentStatusCheck(
      paymentStatus: PaymentStatus.pending,
      rawStatus: 'unknown',
    );
  }

  /// Issues a real refund via `POST /v1/refunds` when configured with a real
  /// Stripe PaymentIntent/Charge ID, or returns a simulated refund in Sandbox mode.
  Future<StripeRefundResult> createRefund({
    required String orderId,
    String? paymentIntentId,
    String? chargeId,
    required int amountCentavos,
  }) async {
    final cleanIntent = (paymentIntentId ?? '').trim();
    final cleanCharge = (chargeId ?? '').trim();
    final isSimulatedId = (cleanIntent.isEmpty && cleanCharge.isEmpty) ||
        cleanIntent.startsWith('pi_test_') ||
        cleanIntent.startsWith('sandbox_') ||
        cleanCharge.startsWith('sandbox_');

    if (!StripeConfig.isConfigured || isSimulatedId) {
      return StripeRefundResult(
        succeeded: true,
        refundId: 're_sandbox_${orderId}_${DateTime.now().millisecondsSinceEpoch}',
        status: 'succeeded',
        isSimulated: true,
      );
    }

    final params = <String, String>{
      if (cleanIntent.isNotEmpty)
        'payment_intent': cleanIntent
      else
        'charge': cleanCharge,
      if (amountCentavos > 0) 'amount': '$amountCentavos',
      'metadata[orderId]': orderId,
    };

    try {
      final response = await _httpClient.post(
        Uri.parse('${StripeConfig.apiBaseUrl}/refunds'),
        headers: {
          'Authorization': 'Bearer ${StripeConfig.effectiveSecretKey}',
          'Content-Type': 'application/x-www-form-urlencoded',
          'Accept': 'application/json',
          'Idempotency-Key': 'cafego_re_$orderId',
        },
        body: Uri(queryParameters: params).query,
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final refundId = decoded['id'] as String?;
        final status = (decoded['status'] as String? ?? 'succeeded').toLowerCase();
        if (status == 'succeeded' || status == 'pending') {
          return StripeRefundResult(
            succeeded: true,
            refundId: refundId,
            status: status,
            isSimulated: false,
          );
        }
        return StripeRefundResult(
          succeeded: false,
          refundId: refundId,
          status: status,
          failureReason: 'Stripe refund returned status "$status".',
          isSimulated: false,
        );
      }

      final errMsg = _extractApiError(response.body, response.statusCode);
      return StripeRefundResult(
        succeeded: false,
        status: 'failed',
        failureReason: errMsg,
        isSimulated: false,
      );
    } catch (e) {
      return StripeRefundResult(
        succeeded: false,
        status: 'failed',
        failureReason: 'Network error requesting Stripe refund: $e',
        isSimulated: false,
      );
    }
  }

  /// Cancels an active PaymentIntent if the customer cancels before paying.
  Future<bool> cancelPaymentIntent(String paymentIntentId) async {
    if (!StripeConfig.isConfigured ||
        paymentIntentId.isEmpty ||
        paymentIntentId.startsWith('pi_test_')) {
      return false;
    }
    try {
      final response = await _httpClient.post(
        Uri.parse(
            '${StripeConfig.apiBaseUrl}/payment_intents/$paymentIntentId/cancel'),
        headers: {
          'Authorization': 'Bearer ${StripeConfig.effectiveSecretKey}',
          'Accept': 'application/json',
        },
      );
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (e) {
      debugPrint('[Stripe] Failed to cancel PaymentIntent: $e');
      return false;
    }
  }

  /// Verifies the `Stripe-Signature` header (`t=<timestamp>,v1=<hmac_hex>`)
  /// using HMAC-SHA256.
  static bool verifyWebhookSignature({
    required String rawPayload,
    required String signatureHeader,
    required String webhookSecret,
  }) {
    if (signatureHeader.isEmpty || webhookSecret.isEmpty) return false;

    String? timestamp;
    final v1Signatures = <String>[];

    for (final part in signatureHeader.split(',')) {
      final idx = part.indexOf('=');
      if (idx <= 0) continue;
      final key = part.substring(0, idx).trim();
      final value = part.substring(idx + 1).trim();
      if (key == 't') timestamp = value;
      if (key == 'v1' && value.isNotEmpty) v1Signatures.add(value);
    }

    if (timestamp == null || timestamp.isEmpty || v1Signatures.isEmpty) {
      return false;
    }

    final signedPayload = '$timestamp.$rawPayload';
    final hmac = Hmac(sha256, utf8.encode(webhookSecret));
    final computed = hmac.convert(utf8.encode(signedPayload)).toString();

    return v1Signatures.any(
      (sig) => sig.toLowerCase() == computed.toLowerCase(),
    );
  }

  /// Parses a Stripe Webhook JSON body (`payment_intent.succeeded`,
  /// `payment_intent.payment_failed`, `payment_intent.canceled`, `charge.refunded`).
  static StripeWebhookEvent? parseWebhookEvent(Map<String, dynamic> body) {
    final eventId = body['id'] as String? ?? '';
    final eventType = body['type'] as String? ?? '';
    final data = body['data'] as Map<String, dynamic>?;
    final obj = data?['object'] as Map<String, dynamic>?;
    if (obj == null) return null;

    final metadata = obj['metadata'] as Map<String, dynamic>? ?? {};
    final orderId = (metadata['orderId'] as String?) ?? '';
    if (orderId.isEmpty) return null;

    final status = switch (eventType) {
      'payment_intent.succeeded' => PaymentStatus.paid,
      'payment_intent.payment_failed' => PaymentStatus.failed,
      'payment_intent.canceled' => PaymentStatus.failed,
      'charge.refunded' => PaymentStatus.refunded,
      _ => PaymentStatus.pending,
    };

    final objectId = obj['id'] as String?;
    final isChargeEvent = eventType.startsWith('charge.');
    final paymentIntentId = isChargeEvent
        ? (obj['payment_intent'] as String?)
        : objectId;
    final paymentId = isChargeEvent
        ? objectId
        : (obj['latest_charge'] as String?);
    final paymentMethodId = obj['payment_method'] as String?;
    final lastError = obj['last_payment_error'] as Map<String, dynamic>?;
    final failureReason = lastError?['message'] as String?;

    return StripeWebhookEvent(
      eventId: eventId,
      eventType: eventType,
      orderId: orderId,
      paymentStatus: status,
      paymentIntentId: paymentIntentId,
      paymentId: paymentId,
      paymentMethodId: paymentMethodId,
      failureReason: failureReason,
    );
  }
}
