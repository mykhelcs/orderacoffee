import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:latlong2/latlong.dart';
import 'package:orderacoffee/backend/models/cart_line.dart';
import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/paymongo_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/frontend/features/cart/cart_provider.dart';

void main() {
  group('Stripe Integration & Webhook Architecture Tests', () {
    final stripe = StripeService();

    const stripeDraft = OrderDraft(
      userId: 'user_stripe_1',
      userName: 'Juan Dela Cruz',
      userEmail: 'juan@cafego.ph',
      items: [
        OrderItem(
          itemId: 'cappuccino',
          name: 'Cappuccino',
          qty: 2,
          unitPrice: 140,
        ),
      ],
      type: OrderType.delivery,
      address: 'BGC High Street, Taguig',
      payment: PaymentMethod.stripe,
      subtotal: 280,
      deliveryFee: kStandardDeliveryFee,
      discount: 0,
    );

    test('buildPaymentIntentFormParams formats centavos, PHP currency, and metadata', () {
      final params = stripe.buildPaymentIntentFormParams(
        orderId: 'ORD-STRIPE-1',
        draft: stripeDraft,
      );

      // (280 + 45) * 100 = 32500 centavos
      expect(params['amount'], '32500');
      expect(params['currency'], 'php');
      expect(params['automatic_payment_methods[enabled]'], 'true');
      expect(params['receipt_email'], 'juan@cafego.ph');
      expect(params['metadata[orderId]'], 'ORD-STRIPE-1');
      expect(params['metadata[userId]'], 'user_stripe_1');
      expect(params['metadata[orderType]'], 'delivery');
    });

    test('createPaymentIntent returns simulated sandbox intent when unconfigured', () async {
      final intent = await stripe.createPaymentIntent(
        orderId: 'ORD-STRIPE-SANDBOX',
        draft: stripeDraft,
      );
      expect(intent.id, startsWith('pi_test_'));
      expect(intent.clientSecret, contains('_secret_sandbox'));
      expect(intent.orderId, 'ORD-STRIPE-SANDBOX');
      expect(intent.amountCentavos, 32500);
      expect(intent.isSimulated, isTrue);
    });

    test('createPaymentIntent sends POST to Stripe payment_intents API when configured', () async {
      addTearDown(StripeConfig.clearRuntimeKeys);
      await StripeConfig.setRuntimeSecretKey('sk_test_mock_stripe');

      Uri? capturedUri;
      String? capturedAuth;
      String? capturedIdempotency;
      Map<String, String>? capturedFields;

      final mockClient = MockClient((request) async {
        capturedUri = request.url;
        capturedAuth =
            request.headers['authorization'] ?? request.headers['Authorization'];
        capturedIdempotency = request.headers['Idempotency-Key'] ??
            request.headers['idempotency-key'];
        capturedFields = request.bodyFields;
        return http.Response(
          jsonEncode({
            'id': 'pi_live_test_123',
            'client_secret': 'pi_live_test_123_secret_abc',
            'amount': 32500,
            'currency': 'php',
            'status': 'requires_payment_method',
          }),
          200,
        );
      });

      final liveService = StripeService(httpClient: mockClient);
      final intent = await liveService.createPaymentIntent(
        orderId: 'ORD-STRIPE-LIVE',
        draft: stripeDraft,
      );

      expect(
        capturedUri.toString(),
        'https://api.stripe.com/v1/payment_intents',
      );
      expect(capturedAuth, 'Bearer sk_test_mock_stripe');
      expect(capturedIdempotency, 'cafego_pi_ORD-STRIPE-LIVE');
      expect(capturedFields?['amount'], '32500');
      expect(capturedFields?['currency'], 'php');
      expect(capturedFields?['metadata[orderId]'], 'ORD-STRIPE-LIVE');
      expect(intent.id, 'pi_live_test_123');
      expect(intent.clientSecret, 'pi_live_test_123_secret_abc');
      expect(intent.isSimulated, isFalse);
      expect(intent.apiError, isNull);
    });

    test('retrievePaymentIntentStatus maps succeeded and failed statuses', () async {
      addTearDown(StripeConfig.clearRuntimeKeys);
      await StripeConfig.setRuntimeSecretKey('sk_test_mock_stripe');

      final mockClient = MockClient((request) async {
        if (request.url.path.endsWith('/pi_ok')) {
          return http.Response(
            jsonEncode({
              'id': 'pi_ok',
              'status': 'succeeded',
              'latest_charge': 'ch_ok_1',
              'payment_method': 'pm_card_1',
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'id': 'pi_fail',
            'status': 'requires_payment_method',
            'last_payment_error': {'message': 'Your card was declined.'},
          }),
          200,
        );
      });

      final liveService = StripeService(httpClient: mockClient);

      final okCheck = await liveService.retrievePaymentIntentStatus('pi_ok');
      expect(okCheck.paymentStatus, PaymentStatus.paid);
      expect(okCheck.paymentId, 'ch_ok_1');
      expect(okCheck.paymentMethodId, 'pm_card_1');

      final failCheck = await liveService.retrievePaymentIntentStatus('pi_fail');
      expect(failCheck.paymentStatus, PaymentStatus.failed);
      expect(failCheck.failureReason, 'Your card was declined.');
    });

    test('verifyWebhookSignature validates Stripe-Signature HMAC-SHA256', () {
      const secret = 'whsec_test_stripe_secret';
      const rawBody =
          '{"id":"evt_stripe_1","type":"payment_intent.succeeded","data":{"object":{"id":"pi_1"}}}';
      const timestamp = '1730000000';

      const signedPayload = '$timestamp.$rawBody';
      final digest = Hmac(sha256, utf8.encode(secret))
          .convert(utf8.encode(signedPayload))
          .toString();
      final header = 't=$timestamp,v1=$digest';

      expect(
        StripeService.verifyWebhookSignature(
          rawPayload: rawBody,
          signatureHeader: header,
          webhookSecret: secret,
        ),
        isTrue,
      );

      expect(
        StripeService.verifyWebhookSignature(
          rawPayload: rawBody,
          signatureHeader: 't=$timestamp,v1=tampered_signature',
          webhookSecret: secret,
        ),
        isFalse,
      );
    });

    test('parseWebhookEvent extracts orderId, paymentIntentId, and status', () {
      final succeededBody = {
        'id': 'evt_101',
        'type': 'payment_intent.succeeded',
        'data': {
          'object': {
            'id': 'pi_abc123',
            'latest_charge': 'ch_xyz987',
            'payment_method': 'pm_visa_4242',
            'metadata': {'orderId': 'ORD-STRIPE-777'},
          },
        },
      };

      final parsed = StripeService.parseWebhookEvent(succeededBody);
      expect(parsed, isNotNull);
      expect(parsed!.eventType, 'payment_intent.succeeded');
      expect(parsed.orderId, 'ORD-STRIPE-777');
      expect(parsed.paymentIntentId, 'pi_abc123');
      expect(parsed.paymentId, 'ch_xyz987');
      expect(parsed.paymentMethodId, 'pm_visa_4242');
      expect(parsed.paymentStatus, PaymentStatus.paid);

      final failedBody = {
        'id': 'evt_102',
        'type': 'payment_intent.payment_failed',
        'data': {
          'object': {
            'id': 'pi_fail_1',
            'last_payment_error': {'message': 'Insufficient funds'},
            'metadata': {'orderId': 'ORD-STRIPE-778'},
          },
        },
      };

      final parsedFail = StripeService.parseWebhookEvent(failedBody);
      expect(parsedFail, isNotNull);
      expect(parsedFail!.paymentStatus, PaymentStatus.failed);
      expect(parsedFail.failureReason, 'Insufficient funds');
    });
  });

  group('PayMongo Integration & Webhook Architecture Tests', () {
    final paymongo = PayMongoService();

    const sampleDraft = OrderDraft(
      userId: 'user_123',
      userName: 'Juan Dela Cruz',
      userEmail: 'juan@cafego.ph',
      items: [
        OrderItem(
          itemId: 'cappuccino',
          name: 'Cappuccino',
          qty: 2,
          unitPrice: 140,
        ),
      ],
      type: OrderType.delivery,
      address: 'BGC High Street, Taguig',
      payment: PaymentMethod.gcash,
      subtotal: 280,
      deliveryFee: kStandardDeliveryFee,
      discount: 0,
    );

    test('buildCheckoutPayload formats centavos, delivery fee, and metadata', () {
      final payload = paymongo.buildCheckoutPayload(
        orderId: 'ORD-999',
        draft: sampleDraft,
      );
      final attrs =
          (payload['data'] as Map<String, dynamic>)['attributes']
              as Map<String, dynamic>;
      final lineItems = attrs['line_items'] as List<dynamic>;

      // 2x Cappuccino (14000 centavos) + Delivery Fee (4500 centavos)
      expect(lineItems.length, 2);
      expect(lineItems[0]['amount'], 14000);
      expect(lineItems[0]['quantity'], 2);
      expect(lineItems[1]['name'], 'Standard Delivery Fee');
      expect(lineItems[1]['amount'], 4500);

      expect(attrs['payment_method_types'], ['gcash']);
      expect(attrs['reference_number'], 'ORD-999');
      expect(attrs['metadata']['orderId'], 'ORD-999');
      expect(attrs['send_email_receipt'], isTrue);
      expect(attrs['billing']['email'], 'juan@cafego.ph');

      const draftNoEmail = OrderDraft(
        userId: 'user_123',
        userName: 'Guest Customer',
        items: [
          OrderItem(
            itemId: 'espresso',
            name: 'Espresso',
            qty: 1,
            unitPrice: 110,
          ),
        ],
        type: OrderType.pickup,
        payment: PaymentMethod.gcash,
        subtotal: 110,
      );
      final noEmailPayload = paymongo.buildCheckoutPayload(
        orderId: 'ORD-NOEMAIL',
        draft: draftNoEmail,
      );
      final noEmailAttrs = (noEmailPayload['data']
          as Map<String, dynamic>)['attributes'] as Map<String, dynamic>;
      expect(noEmailAttrs['send_email_receipt'], isTrue);
      expect(
        (noEmailAttrs['billing'] as Map<String, dynamic>).containsKey('email'),
        isFalse,
      );
    });

    test('createCheckoutSession returns valid checkout session URL', () async {
      final session = await paymongo.createCheckoutSession(
        orderId: 'ORD-999',
        draft: sampleDraft,
      );
      expect(session.id, startsWith('cs_'));
      expect(session.checkoutUrl, contains('checkout.paymongo.com'));
      expect(session.referenceNumber, 'ORD-999');
    });

    test(
      'createCheckoutSession sends POST to PayMongo checkout_sessions API when configured',
      () async {
        addTearDown(PayMongoConfig.clearRuntimeKeys);
        PayMongoConfig.setRuntimeSecretKey('sk_test_mock_key');

        Uri? capturedUri;
        String? capturedAuth;
        Map<String, dynamic>? capturedBody;

        final mockClient = MockClient((request) async {
          capturedUri = request.url;
          capturedAuth =
              request.headers['authorization'] ?? request.headers['Authorization'];
          capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            jsonEncode({
              'data': {
                'id': 'cs_live_test_123',
                'attributes': {
                  'checkout_url':
                      'https://checkout.paymongo.com/cs_live_test_123',
                  'reference_number': 'ORD-LIVE-1',
                },
              },
            }),
            200,
          );
        });

        final liveService = PayMongoService(httpClient: mockClient);
        final session = await liveService.createCheckoutSession(
          orderId: 'ORD-LIVE-1',
          draft: sampleDraft,
        );

        expect(
          capturedUri.toString(),
          'https://api.paymongo.com/v1/checkout_sessions',
        );
        expect(
          capturedAuth,
          'Basic ${base64Encode(utf8.encode('sk_test_mock_key:'))}',
        );
        final attrs =
            capturedBody?['data']?['attributes'] as Map<String, dynamic>?;
        expect(attrs?['reference_number'], 'ORD-LIVE-1');
        expect(session.id, 'cs_live_test_123');
        expect(
          session.checkoutUrl,
          'https://checkout.paymongo.com/cs_live_test_123',
        );
        expect(session.isSimulated, isFalse);
        expect(session.apiError, isNull);
      },
    );

    test(
      'retrieveCheckoutSessionStatus queries PayMongo API and maps paid status',
      () async {
        addTearDown(PayMongoConfig.clearRuntimeKeys);
        PayMongoConfig.setRuntimeSecretKey('sk_test_mock_key');

        Uri? capturedUri;
        final mockClient = MockClient((request) async {
          capturedUri = request.url;
          return http.Response(
            jsonEncode({
              'data': {
                'id': 'cs_live_123',
                'attributes': {
                  'status': 'active',
                  'payments': [
                    {
                      'attributes': {'status': 'paid'},
                    },
                  ],
                  'payment_intent': {
                    'attributes': {'status': 'succeeded'},
                  },
                },
              },
            }),
            200,
          );
        });

        final liveService = PayMongoService(httpClient: mockClient);
        final status =
            await liveService.retrieveCheckoutSessionStatus('cs_live_123');

        expect(
          capturedUri.toString(),
          'https://api.paymongo.com/v1/checkout_sessions/cs_live_123',
        );
        expect(status, PaymentStatus.paid);
      },
    );

    test(
      'ReceiptEmailService formats receipt, posts webhook, and records sent recipient',
      () async {
        addTearDown(ReceiptEmailService.clearSentHistory);
        Map<String, dynamic>? capturedEmailBody;
        Uri? capturedWebhookUri;

        final mockClient = MockClient((request) async {
          capturedWebhookUri = request.url;
          capturedEmailBody = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response('{"ok":true}', 200);
        });

        final emailService = ReceiptEmailService(
          httpClient: mockClient,
          webhookUrlOverride: 'https://mail.cafego.test/send-receipt',
        );

        const order = Order(
          id: 'ORD-EMAIL-42',
          userId: 'user_42',
          userName: 'Maria Santos',
          userEmail: 'maria@cafego.ph',
          items: [
            OrderItem(
              itemId: 'latte',
              name: 'Caramel Oat Latte',
              qty: 2,
              unitPrice: 165,
            ),
          ],
          subtotal: 330,
          deliveryFee: 0,
          discount: 0,
          total: 330,
          type: OrderType.pickup,
          pickupTime: 'ASAP (10-15 mins)',
          branchName: 'CafeGO IT Park',
          payment: PaymentMethod.gcash,
          paymentStatus: PaymentStatus.paid,
          status: OrderStatus.received,
          paymongoPaymentId: 'pay_live_987',
        );

        final result = await emailService.sendOrderReceipt(order);

        expect(result.sent, isTrue);
        expect(result.recipientEmail, 'maria@cafego.ph');
        expect(result.channel, 'webhook');
        expect(
          capturedWebhookUri.toString(),
          'https://mail.cafego.test/send-receipt',
        );
        expect(capturedEmailBody?['to'], 'maria@cafego.ph');
        expect(capturedEmailBody?['orderId'], 'ORD-EMAIL-42');
        expect(result.plainTextBody, contains('ORD-EMAIL-42'));
        expect(result.plainTextBody, contains('Caramel Oat Latte'));
        expect(result.plainTextBody, contains('330.00'));
        expect(result.plainTextBody, contains('PAID'));
        expect(result.htmlBody, contains('Caramel Oat Latte'));
        expect(
          ReceiptEmailService.sentRecipientFor('ORD-EMAIL-42'),
          'maria@cafego.ph',
        );
      },
    );

    test('verifyWebhookSignature validates HMAC-SHA256 signature and rejects tampering', () {
      const secret = 'whsec_test_secret_key';
      const rawBody =
          '{"data":{"id":"evt_1","attributes":{"type":"checkout_session.payment.paid"}}}';
      const timestamp = '1730000000';

      const signedPayload = '$timestamp.$rawBody';
      final digest = Hmac(sha256, utf8.encode(secret))
          .convert(utf8.encode(signedPayload))
          .toString();
      final header = 't=$timestamp,te=$digest,li=';

      expect(
        PayMongoService.verifyWebhookSignature(
          rawPayload: rawBody,
          signatureHeader: header,
          webhookSecret: secret,
        ),
        isTrue,
      );

      expect(
        PayMongoService.verifyWebhookSignature(
          rawPayload: rawBody,
          signatureHeader: 't=$timestamp,te=invalid_signature,li=',
          webhookSecret: secret,
        ),
        isFalse,
      );
    });

    test('parseWebhookEvent extracts orderId, paymentId, and paid status', () {
      final eventBody = {
        'data': {
          'id': 'evt_123',
          'attributes': {
            'type': 'checkout_session.payment.paid',
            'data': {
              'id': 'cs_abc123',
              'attributes': {
                'reference_number': 'ORD-777',
                'metadata': {'orderId': 'ORD-777'},
                'payments': [
                  {'id': 'pay_xyz987'}
                ],
              },
            },
          },
        },
      };

      final parsed = PayMongoService.parseWebhookEvent(eventBody);
      expect(parsed, isNotNull);
      expect(parsed!.eventType, 'checkout_session.payment.paid');
      expect(parsed.orderId, 'ORD-777');
      expect(parsed.checkoutSessionId, 'cs_abc123');
      expect(parsed.paymentId, 'pay_xyz987');
      expect(parsed.paymentStatus, PaymentStatus.paid);
    });
  });

  group('Geolocation & Live Order Map Routing Tests', () {
    test('kCafeBranches provides 4 Cebu branches with coordinates', () {
      expect(kCafeBranches.length, 4);
      final itPark = LocationService.findBranch('itpark');
      expect(itPark.name, contains('IT Park'));
      expect(itPark.city, 'Cebu City');
    });

    test('Distance, ETA, and route waypoint interpolation work accurately in Cebu', () {
      const origin = LatLng(10.3304, 123.9064); // Cebu IT Park
      const dest = LatLng(10.3103, 123.8936); // Fuente Osmena

      final km = LocationService.computeDistanceKm(origin, dest);
      expect(km, greaterThan(2.0));
      expect(km, lessThan(4.0));

      final eta = LocationService.computeEtaMinutes(origin, dest);
      expect(eta, greaterThanOrEqualTo(5));

      final waypoints = LocationService.generateRouteWaypoints(origin, dest);
      expect(waypoints.length, 5);
      expect(waypoints.first, origin);
      expect(waypoints.last, dest);
    });
  });

  group('Cart Line Merging & Customization Equality Tests', () {
    const testItem = MenuItem(
      id: 'latte',
      name: 'Latte',
      category: 'Hot Coffee',
      description: 'Smooth espresso',
      basePrice: 150,
    );

    test('CartNotifier merges identical lines and separates distinct customizations', () {
      final notifier = CartNotifier();
      const customOat = CartCustomizations(
        size: SizeOption(label: 'Large', delta: 20),
        milk: MilkOption(label: 'Oat', delta: 25),
        sugar: '50%',
      );
      const customSoy = CartCustomizations(
        size: SizeOption(label: 'Large', delta: 20),
        milk: MilkOption(label: 'Soy', delta: 20),
        sugar: '50%',
      );

      notifier.addLine(testItem, customOat, 1);
      notifier.addLine(testItem, customOat, 2);
      expect(notifier.state.lines.length, 1);
      expect(notifier.state.lines.first.qty, 3);

      notifier.addLine(testItem, customSoy, 1);
      expect(notifier.state.lines.length, 2);
      expect(notifier.state.itemCount, 4);
    });
  });

  group('Order Labels & Dine-In Table Occupancy Tests', () {
    test('Order exposes productTitle, shortCode, and accurate customerStatusLabel', () {
      const unpaidReceived = Order(
        id: 'qNwi5eJwEzdGhloPJKDK',
        userId: 'u1',
        userName: 'Juan',
        items: [
          OrderItem(itemId: 'latte', name: 'Spanish Latte', qty: 1, unitPrice: 140),
        ],
        total: 140,
        type: OrderType.pickup,
        payment: PaymentMethod.gcash,
        paymentStatus: PaymentStatus.pending,
        status: OrderStatus.received,
      );
      expect(unpaidReceived.productTitle, 'Spanish Latte');
      expect(unpaidReceived.shortCode, '#BBJKDK');
      expect(unpaidReceived.customerStatusLabel, 'Pending Payment');

      final paidReceived = unpaidReceived.copyWith(
        paymentStatus: PaymentStatus.paid,
      );
      expect(paidReceived.customerStatusLabel, 'Pending Prep');

      final readyDelivery = unpaidReceived.copyWith(
        type: OrderType.delivery,
        status: OrderStatus.ready,
      );
      expect(readyDelivery.customerStatusLabel, 'Ready for Rider');

      final outForDelivery = unpaidReceived.copyWith(
        type: OrderType.delivery,
        status: OrderStatus.outForDelivery,
      );
      expect(outForDelivery.customerStatusLabel, 'Out for Delivery');
    });

    test('OrderRepository locks occupied dine-in tables until staff marks them available', () async {
      addTearDown(OrderRepository.clearTableOccupancyForTesting);
      final repo = OrderRepository();
      final orderId = await repo.placeOrder(
        const OrderDraft(
          userId: 'cust-1',
          userName: 'Ana',
          items: [
            OrderItem(itemId: 'mocha', name: 'Mocha', qty: 1, unitPrice: 150),
          ],
          type: OrderType.dineIn,
          branchId: 'branch-itpark',
          tableNo: 'Table 3',
        ),
      );
      final activeOrder = await repo.getOrder(orderId);
      expect(
        OrderRepository.isTableOccupiedForBranch(
          'branch-itpark',
          'Table 3',
          [activeOrder],
        ),
        isTrue,
      );
      expect(
        OrderRepository.isTableOccupiedForBranch(
          'branch-itpark',
          'Open Seating',
          [activeOrder],
        ),
        isFalse,
      );

      await repo.markTableAvailable(
        branchId: 'branch-itpark',
        tableNo: 'Table 3',
        orderId: orderId,
      );
      final releasedOrder = await repo.getOrder(orderId);
      expect(releasedOrder.tableReleased, isTrue);
      expect(
        OrderRepository.isTableOccupiedForBranch(
          'branch-itpark',
          'Table 3',
          [releasedOrder],
        ),
        isFalse,
      );
    });
  });
}
