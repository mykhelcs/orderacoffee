import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:latlong2/latlong.dart';
import 'package:mailer/mailer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:orderacoffee/backend/models/menu_item.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/menu_repository.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/repositories/order_repository.dart';
import 'package:orderacoffee/backend/repositories/rating_repository.dart';
import 'package:orderacoffee/backend/repositories/user_repository.dart';
import 'package:orderacoffee/backend/seed/seed_menu_data.dart';
import 'package:orderacoffee/backend/services/cloudinary_service.dart';
import 'package:orderacoffee/backend/services/location_service.dart';
import 'package:orderacoffee/backend/services/receipt_email_service.dart';
import 'package:orderacoffee/backend/services/smtp_service.dart';
import 'package:orderacoffee/backend/services/stripe_service.dart';
import 'package:orderacoffee/core/url_opener_stub.dart' as url_opener;
import 'package:orderacoffee/frontend/features/admin/admin_screen.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/cart/cart_screen.dart';
import 'package:orderacoffee/frontend/features/checkout/checkout_screen.dart';
import 'package:orderacoffee/frontend/features/driver/driver_screen.dart';
import 'package:orderacoffee/frontend/features/menu/menu_provider.dart';
import 'package:orderacoffee/frontend/features/menu/menu_screen.dart';
import 'package:orderacoffee/frontend/features/orders/order_history_screen.dart';
import 'package:orderacoffee/frontend/features/orders/order_receipt_screen.dart';
import 'package:orderacoffee/frontend/features/orders/order_tracking_screen.dart';
import 'package:orderacoffee/frontend/features/orders/orders_provider.dart';
import 'package:orderacoffee/frontend/features/orders/rating_provider.dart';
import 'package:orderacoffee/frontend/features/staff/staff_screen.dart';
import 'package:orderacoffee/frontend/theme/theme.dart';
import 'package:orderacoffee/frontend/widgets/live_order_map.dart';
import 'package:orderacoffee/frontend/widgets/order_card.dart';

/// 1x1 valid transparent PNG bytes so Image.memory / uploadPhoto work cleanly.
final Uint8List _kSamplePngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _FakeImagePickerPlatform extends ImagePickerPlatform {
  int pickCalls = 0;

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    pickCalls++;
    return XFile.fromData(
      _kSamplePngBytes,
      name: 'matcha_cloud.png',
      mimeType: 'image/png',
    );
  }
}

class _FakeLocationService extends LocationService {
  GpsLocationOutcome nextOutcome = const GpsLocationOutcome(
    status: GpsLocationStatus.serviceDisabled,
    errorMessage:
        'Location services are turned off. Turn on GPS to pin your delivery location.',
  );
  int openLocationSettingsCalls = 0;
  int openAppSettingsCalls = 0;

  @override
  Future<GpsLocationOutcome> detectCurrentLocation() async => nextOutcome;

  @override
  Future<bool> openLocationSettings() async {
    openLocationSettingsCalls++;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalls++;
    return true;
  }

  @override
  Future<LatLng?> geocodeAddress(String address) async {
    // ~2.3 km from nearest branch (Fuente Osmena) for realistic distance-based ETA verification
    return const LatLng(10.2950, 123.8900);
  }

  @override
  Future<String?> reverseGeocode(LatLng coords) async {
    return 'Ayala Center Cebu, Cebu City';
  }
}

class _SwitchableAuthNotifier extends StateNotifier<AuthState>
    implements AuthNotifier {
  _SwitchableAuthNotifier(UserProfile initial, this._userRepo)
      : super(AuthState(profile: initial));

  final UserRepository _userRepo;

  void switchProfile(UserProfile next) {
    state = AuthState(profile: next);
  }

  @override
  Future<void> syncOrderStampDelta(int delta, {String? targetUserId}) async {
    final uid = (targetUserId != null && targetUserId.isNotEmpty)
        ? targetUserId
        : (state.profile?.uid ?? '');
    if (uid.isEmpty || delta == 0) return;

    final current = state.profile;
    if (current != null && current.uid == uid) {
      final nextStamps = (current.stamps + delta).clamp(0, 1 << 30);
      state = AuthState(profile: current.copyWith(stamps: nextStamps));
    }
  }

  @override
  Future<void> refreshProfile() async {
    final uid = state.profile?.uid ?? '';
    if (uid.isEmpty) return;
    try {
      final fresh = await _userRepo.getProfile(uid);
      state = AuthState(profile: fresh);
    } catch (_) {}
  }

  @override
  void clearActiveRewardCode() {
    state = state.copyWith(clearRewardCode: true);
  }

  @override
  Future<void> signOut() async {
    state = const AuthState();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpFrames(WidgetTester tester, [int count = 8]) async {
  for (int i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  expect(finder, findsAtLeastNWidgets(1), reason: 'Expected widget for $finder');
  await tester.ensureVisible(finder.first);
  await _pumpFrames(tester, 4);
  await tester.tap(finder.first);
  await _pumpFrames(tester, 8);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Full 6-Step Walkthrough E2E — clicking every button across Admin, Customer, Staff, Driver & Analytics',
    (tester) async {
      // Use realistic mobile viewport (390x844) to catch responsive/overflow issues too
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;

      SharedPreferences.setMockInitialValues({});
      ReceiptEmailService.clearSentHistory();
      StripeConfig.clearRuntimeKeys();

      // Track external URL launches (tel:, google maps, etc.)
      final launchedUrls = <String>[];
      url_opener.externalUrlLauncherOverride = (url, {bool newTab = true}) async {
        launchedUrls.add(url);
        return true;
      };

      // Mock ImagePickerPlatform for Step 1 Cloudinary upload button
      final prevPicker = ImagePickerPlatform.instance;
      final fakePicker = _FakeImagePickerPlatform();
      ImagePickerPlatform.instance = fakePicker;

      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        url_opener.externalUrlLauncherOverride = null;
        ImagePickerPlatform.instance = prevPicker;
        ReceiptEmailService.clearSentHistory();
      });

      // Shared Firestore & repositories for all 4 roles
      final fakeFs = FakeFirebaseFirestore();
      final userRepo = UserRepository(firestore: fakeFs);
      final orderRepo = OrderRepository(firestore: fakeFs);
      final ratingRepo = RatingRepository(firestore: fakeFs);
      final notifRepo = NotificationRepository(firestore: fakeFs);

      // Step 1: Real CloudinaryService with MockClient verifying Spark-free HTTPS upload
      final cloudinaryUploadUrls = <Uri>[];
      final mockCloudinaryHttp = MockClient((request) async {
        cloudinaryUploadUrls.add(request.url);
        return http.Response(
          jsonEncode({
            'secure_url':
                'https://res.cloudinary.com/cafego-demo/image/upload/v1/cafego/menu/matcha_cloud.jpg',
          }),
          200,
        );
      });
      final cloudinaryService = CloudinaryService(
        httpClient: mockCloudinaryHttp,
        cloudNameOverride: 'cafego-demo',
        uploadPresetOverride: 'cafego_unsigned',
        folderOverride: 'cafego',
      );
      final menuRepo = MenuRepository(
        firestore: fakeFs,
        cloudinary: cloudinaryService,
      );

      // Real ReceiptEmailService backed by mock Gmail SMTP transport
      final sentSmtpMessages = <Message>[];
      final fakeSmtp = SmtpService(
        username: 'cafego.receipts@gmail.com',
        password: 'app-password-1234',
        senderEmail: 'cafego.receipts@gmail.com',
        host: 'smtp.gmail.com',
        port: 465,
        ssl: true,
        sendFunction: (message, server) async {
          sentSmtpMessages.add(message);
          return SendReport(
            message,
            DateTime.now(),
            DateTime.now(),
            DateTime.now(),
          );
        },
      );
      final receiptEmailService = ReceiptEmailService(smtpService: fakeSmtp);
      final fakeLocation = _FakeLocationService();

      // Seed accounts for Admin, Customer, Staff, Driver
      const adminProfile = UserProfile(
        uid: 'admin_uid_1',
        name: 'Admin Boss',
        email: 'admin@cafego.ph',
        phone: '+63 917 000 0001',
        role: 'admin',
      );
      const customerProfile = UserProfile(
        uid: 'customer_uid_1',
        name: 'Maria Clara',
        email: 'customer@cafego.ph',
        phone: '+63 917 555 0101',
        role: 'customer',
        stamps: 0,
      );
      const staffProfile = UserProfile(
        uid: 'staff_uid_1',
        name: 'Barista Ken',
        email: 'staff@cafego.ph',
        phone: '+63 917 000 0002',
        role: 'staff',
      );
      const driverProfile = UserProfile(
        uid: 'driver_uid_1',
        name: 'Rider Marco',
        email: 'driver@cafego.ph',
        phone: '+63 917 000 0003',
        role: 'driver',
        vehicleType: 'motorcycle',
        vehicleNumber: 'CEB-7788',
        isAvailable: false,
      );

      for (final p in [
        adminProfile,
        customerProfile,
        staffProfile,
        driverProfile,
      ]) {
        await fakeFs.collection('users').doc(p.uid).set(p.toMap());
      }

      // Seed 2 initial drinks in Firestore menu collection
      const americano = MenuItem(
        id: 'espresso-americano',
        name: 'Americano',
        category: 'Hot Coffee',
        description: 'Rich double espresso topped with hot water.',
        basePrice: 120,
        isAvailable: true,
        stock: 30,
        options: defaultDrinkOptions,
      );
      const cappuccino = MenuItem(
        id: 'espresso-cappuccino',
        name: 'Cappuccino',
        category: 'Hot Coffee',
        description: 'Velvety microfoam over bold espresso.',
        basePrice: 140,
        isAvailable: true,
        stock: 30,
        options: defaultDrinkOptions,
      );
      await fakeFs
          .collection('menu')
          .doc(americano.id)
          .set(americano.toMap());
      await fakeFs
          .collection('menu')
          .doc(cappuccino.id)
          .set(cappuccino.toMap());

      final authNotifier = _SwitchableAuthNotifier(adminProfile, userRepo);

      final router = GoRouter(
        initialLocation: '/admin',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) => const Scaffold(body: MenuScreen()),
          ),
          GoRoute(
            path: '/cart',
            builder: (_, __) => const Scaffold(body: CartScreen()),
          ),
          GoRoute(
            path: '/checkout',
            builder: (_, __) => const CheckoutScreen(),
          ),
          GoRoute(
            path: '/orders',
            builder: (_, __) => const Scaffold(body: OrderHistoryScreen()),
          ),
          GoRoute(
            path: '/order/:id',
            builder: (_, state) => OrderTrackingScreen(
              orderId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/order-receipt/:id',
            builder: (_, state) => OrderReceiptScreen(
              orderId: state.pathParameters['id']!,
            ),
          ),
          GoRoute(
            path: '/staff',
            builder: (_, __) => const StaffScreen(),
          ),
          GoRoute(
            path: '/driver',
            builder: (_, __) => const DriverScreen(),
          ),
          GoRoute(
            path: '/admin',
            builder: (_, __) => const AdminScreen(),
          ),
          GoRoute(
            path: '/profile',
            builder: (_, __) => const Scaffold(body: Text('Profile')),
          ),
          GoRoute(
            path: '/login',
            builder: (_, __) => const Scaffold(body: Text('Login')),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((ref) => authNotifier),
            userRepositoryProvider.overrideWithValue(userRepo),
            menuRepositoryProvider.overrideWithValue(menuRepo),
            orderRepositoryProvider.overrideWithValue(orderRepo),
            ratingRepositoryProvider.overrideWithValue(ratingRepo),
            notificationEventRepositoryProvider.overrideWithValue(notifRepo),
            receiptEmailServiceProvider.overrideWithValue(receiptEmailService),
            stripeServiceProvider.overrideWithValue(StripeService()),
            locationServiceProvider.overrideWithValue(fakeLocation),
          ],
          child: MaterialApp.router(
            theme: appLightTheme,
            routerConfig: router,
          ),
        ),
      );
      await _pumpFrames(tester, 10);

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 1 — Admin: Spark-Free Menu Upload (Cloudinary)
      // ═══════════════════════════════════════════════════════════════════════
      // Switch to Catalog tab
      await _tapVisible(tester, find.text('Catalog'));
      // Tap Add Item button
      await _tapVisible(tester, find.byKey(const Key('adminAddProductButton')));
      expect(find.text('Add New Product'), findsOneWidget);

      // Fill product details
      await tester.enterText(
        find.widgetWithText(TextField, 'Product Name'),
        'Matcha Cloud Latte',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Base Price (₱)'),
        '185',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Stock Units'),
        '25',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Description'),
        'Ceremonial Uji matcha topped with sweet cream cloud.',
      );
      await _pumpFrames(tester, 4);

      // Click "Upload Picture" -> triggers ImagePicker -> CloudinaryService HTTPS upload
      await _tapVisible(tester, find.text('Upload Picture'));
      await _pumpFrames(tester, 10);

      expect(fakePicker.pickCalls, 1, reason: 'Upload Picture should invoke ImagePicker');
      expect(
        cloudinaryUploadUrls.map((u) => u.toString()),
        contains('https://api.cloudinary.com/v1_1/cafego-demo/image/upload'),
        reason: 'Menu image must upload straight to Cloudinary (Spark-free)',
      );
      // Verify HTTPS URL populated and Image.network preview rendered immediately
      expect(find.text('Change Photo'), findsOneWidget);
      expect(find.text('Remove photo'), findsOneWidget);
      final previewNetworkImg = find.byWidgetPredicate(
        (w) =>
            w is Image &&
            w.image is NetworkImage &&
            (w.image as NetworkImage).url ==
                'https://res.cloudinary.com/cafego-demo/image/upload/v1/cafego/menu/matcha_cloud.jpg',
      );
      expect(
        previewNetworkImg,
        findsOneWidget,
        reason: 'Uploaded Cloudinary HTTPS image should render immediately',
      );

      // Tap Create button to persist new product
      await _tapVisible(tester, find.text('Create'));
      await _pumpFrames(tester, 10);

      // Verify persisted in Firestore with Cloudinary URL
      final menuSnap = await fakeFs.collection('menu').get();
      final createdDoc = menuSnap.docs
          .where((d) => d.data()['name'] == 'Matcha Cloud Latte')
          .firstOrNull;
      expect(createdDoc, isNotNull, reason: 'New product should be created in Firestore');
      expect(
        createdDoc!.data()['imageUrl'],
        'https://res.cloudinary.com/cafego-demo/image/upload/v1/cafego/menu/matcha_cloud.jpg',
      );

      // Verify all 37 default catalog items are hosted exclusively on Cloudinary (zero Unsplash/base64)
      expect(kDefaultMenuItems.length, 37);
      for (final seedItem in kDefaultMenuItems) {
        expect(
          seedItem.imageUrl,
          startsWith('https://res.cloudinary.com/dtom7mrnv/'),
          reason: '${seedItem.id} must be hosted on Cloudinary',
        );
      }

      debugPrint('>>> STEP 1 PASSED: Admin Cloudinary Upload & 37 Cloudinary Catalog Items Verified');

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 2 — Customer: Checkout Validation, Stripe Cancel & Real Order Creation
      // ═══════════════════════════════════════════════════════════════════════
      authNotifier.switchProfile(customerProfile);
      router.go('/');
      await _pumpFrames(tester, 12);

      // Add Drink 1: Americano
      await _tapVisible(tester, find.text('Americano'));
      await _tapVisible(tester, find.text('Add to Cart'));
      await _pumpFrames(tester, 8);

      // Add Drink 2: Cappuccino
      await _tapVisible(tester, find.text('Cappuccino'));
      await _tapVisible(tester, find.text('Add to Cart'));
      await _pumpFrames(tester, 8);

      // Navigate to Cart and tap "Go to checkout" immediately (floating SnackBar must not block it)
      router.go('/cart');
      await _pumpFrames(tester, 10);
      expect(find.text('Americano'), findsAtLeastNWidgets(1));
      expect(find.text('Cappuccino'), findsAtLeastNWidgets(1));
      await _tapVisible(tester, find.text('Go to checkout'));
      await _pumpFrames(tester, 10);

      expect(find.text('Checkout'), findsOneWidget);

      // Verify Pickup -> toggle To-Go vs Dine-In (table selector + serveware)
      expect(find.text('To-Go'), findsOneWidget);
      expect(find.text('Dine-In'), findsOneWidget);
      await _tapVisible(tester, find.text('Dine-In'));
      expect(find.text('Table Seating'), findsOneWidget);
      expect(find.text('Serveware'), findsOneWidget);

      // Verify Cash is disabled for in-store Dine-In / Pickup orders
      final disabledCashChip = tester.widget<ChoiceChip>(
        find.ancestor(
          of: find.text('Cash (Online payment required)'),
          matching: find.byType(ChoiceChip),
        ),
      );
      expect(
        disabledCashChip.onSelected,
        isNull,
        reason: 'Cash must be disabled for in-store Dine-In/Pickup orders',
      );

      // Switch back to To-Go Pickup & verify dynamic Estimated Prep Time displays
      await _tapVisible(tester, find.text('To-Go'));
      await tester.scrollUntilVisible(
        find.text('Estimated Prep Time'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpFrames(tester, 4);
      expect(find.text('Estimated Prep Time'), findsOneWidget);
      expect(find.byKey(const Key('checkout_eta_value')), findsOneWidget);

      // Select Card (Stripe) payment method
      await _tapVisible(tester, find.text('Card'));

      // Stripe Cancel flow: Place order -> Cancel Payment & Return to Checkout
      await _tapVisible(tester, find.text('Place order'));
      await _pumpFrames(tester, 10);

      expect(find.text('Card Payment'), findsOneWidget);
      await _tapVisible(
        tester,
        find.byKey(const Key('cancel_stripe_payment_btn')),
      );
      await _pumpFrames(tester, 10);

      // Must remain on Checkout, cart intact, zero phantom Cancelled orders!
      expect(find.byType(CheckoutScreen), findsOneWidget);
      expect(find.text('Americano'), findsAtLeastNWidgets(1));
      expect(find.text('Cappuccino'), findsAtLeastNWidgets(1));
      final ordersAfterStripeCancel = await fakeFs.collection('orders').get();
      expect(
        ordersAfterStripeCancel.docs,
        isEmpty,
        reason: 'Cancelling Stripe sheet must NOT leave any phantom Cancelled order',
      );

      // Now place Order #1: Paid Stripe Pickup order immediately after Stripe cancel
      await _tapVisible(tester, find.text('Place order'));
      await _pumpFrames(tester, 10);

      // Click Authorize Payment Now BEFORE filling card fields -> must validate & block
      await _tapVisible(tester, find.text('Authorize Payment Now'));
      expect(find.text('Card Payment'), findsOneWidget);

      // Enter valid card inputs & Authorize Payment Now
      await tester.enterText(
        find.widgetWithText(TextField, 'Card Number (Visa / Mastercard)'),
        '4242424242424242',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'MM/YY'),
        '12/28',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'CVC'),
        '424',
      );
      await _pumpFrames(tester, 4);
      await _tapVisible(tester, find.text('Authorize Payment Now'));
      await _pumpFrames(tester, 14);

      final ordersAfterPaidPickup = await fakeFs.collection('orders').get();
      expect(ordersAfterPaidPickup.docs.length, 1);
      final paidPickupOrderId = ordersAfterPaidPickup.docs.first.id;
      final paidPickupData = ordersAfterPaidPickup.docs.first.data();
      expect(paidPickupData['type'], 'pickup');
      expect(paidPickupData['paymentStatus'], 'paid');
      expect(
        sentSmtpMessages.length,
        1,
        reason: 'Paid Stripe order must automatically send receipt email via Gmail SMTP',
      );

      // Add a drink for Order #2 (Cash on Delivery)
      router.go('/');
      await _pumpFrames(tester, 10);
      await _tapVisible(tester, find.text('Cappuccino'));
      await _tapVisible(tester, find.text('Add to Cart'));
      await _pumpFrames(tester, 8);

      router.go('/cart');
      await _pumpFrames(tester, 8);
      await _tapVisible(tester, find.text('Go to checkout'));
      await _pumpFrames(tester, 10);

      // Switch to Delivery while GPS is OFF -> verify Location Settings prompt
      fakeLocation.nextOutcome = const GpsLocationOutcome(
        status: GpsLocationStatus.serviceDisabled,
        errorMessage: 'Location services are off.',
      );
      await _tapVisible(tester, find.text('Delivery'));
      await _pumpFrames(tester, 10);

      expect(find.text('Device Location Is Off'), findsOneWidget);
      expect(find.text('Location Settings'), findsOneWidget);
      expect(find.text('Enter Manually'), findsOneWidget);
      await _tapVisible(tester, find.text('Location Settings'));
      expect(fakeLocation.openLocationSettingsCalls, 1);

      // Enter delivery address manually
      await tester.enterText(
        find.byWidgetPredicate(
          (w) =>
              w is TextField &&
              (w.decoration?.hintText?.contains('Delivery address') ?? false),
        ),
        'Ayala Center Cebu, Cebu City',
      );
      await _pumpFrames(tester, 4);

      // Tap "Call upon arrival" -> verify read-only primary phone + enter backup number
      await _tapVisible(tester, find.text('Call upon arrival'));
      await _pumpFrames(tester, 8);

      expect(
        find.byKey(const Key('call_upon_arrival_primary_phone')),
        findsOneWidget,
      );
      expect(find.text('+63 917 555 0101'), findsOneWidget);
      // Enter backup mobile (10 digits starting with 9)
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextFormField),
        ),
        '9182223344',
      );
      await _pumpFrames(tester, 4);
      await _tapVisible(tester, find.text('Confirm'));
      await _pumpFrames(tester, 8);

      // Scroll down to Order Summary & verify dynamic distance-based Estimated Delivery row renders cleanly on mobile viewport
      await tester.scrollUntilVisible(
        find.text('Estimated Delivery'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpFrames(tester, 4);
      expect(find.text('Estimated Delivery'), findsOneWidget);
      final deliveryCheckoutEta = tester
          .widget<Text>(find.byKey(const Key('checkout_eta_value')))
          .data!;
      expect(deliveryCheckoutEta, contains('mins'));

      // Switch payment to Cash on delivery & Place order
      await _tapVisible(
        tester,
        find.ancestor(
          of: find.text('Cash on delivery'),
          matching: find.byType(ChoiceChip),
        ),
      );
      await _tapVisible(tester, find.text('Place order'));
      await _pumpFrames(tester, 14);

      final ordersAfterBoth = await fakeFs.collection('orders').get();
      expect(ordersAfterBoth.docs.length, 2);
      final codDeliveryDoc = ordersAfterBoth.docs
          .firstWhere((d) => d.id != paidPickupOrderId);
      final codDeliveryOrderId = codDeliveryDoc.id;
      expect(codDeliveryDoc.data()['type'], 'delivery');
      expect(codDeliveryDoc.data()['payment'], 'cash');
      expect(codDeliveryDoc.data()['paymentStatus'], 'unpaid');
      expect(codDeliveryDoc.data()['customerPhone'], '+63 917 555 0101');
      expect(codDeliveryDoc.data()['customerBackupPhone'], '+63 918 222 3344');
      // Verify dynamic distance-based ETA snapshot fields persisted on Firestore order
      expect(codDeliveryDoc.data()['estimatedDistanceKm'], greaterThan(1.0));
      expect(codDeliveryDoc.data()['estimatedPrepMinutes'], greaterThanOrEqualTo(5));
      expect(codDeliveryDoc.data()['estimatedTravelMinutes'], greaterThanOrEqualTo(3));
      expect(
        codDeliveryDoc.data()['estimatedTotalMinutes'],
        (codDeliveryDoc.data()['estimatedPrepMinutes'] as int) +
            (codDeliveryDoc.data()['estimatedTravelMinutes'] as int),
      );
      expect(codDeliveryDoc.data()['estimatedDeliveryAt'], isNotNull);

      // Ensure unpaid COD order did NOT falsely email a receipt yet
      expect(
        sentSmtpMessages.length,
        1,
        reason: 'Unpaid COD order must NEVER send an email receipt before payment',
      );

      debugPrint('>>> STEP 2 PASSED: Customer Checkout, Stripe Cancel, Paid Pickup + COD Delivery');

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 3 — Customer: Orders Hierarchy & Honest Receipt State
      // ═══════════════════════════════════════════════════════════════════════
      router.go('/orders');
      await _pumpFrames(tester, 12);

      expect(find.text('Your orders'), findsOneWidget);
      expect(find.text('All (2)'), findsOneWidget);
      expect(find.text('Active (2)'), findsOneWidget);
      // Note: "Past" was intentionally renamed to "Completed" per prior user instruction
      expect(find.text('Completed (0)'), findsOneWidget);
      expect(find.text('Cancelled (0)'), findsOneWidget);

      // Click through all filter chips
      await _tapVisible(tester, find.text('Active (2)'));
      await _tapVisible(tester, find.text('Completed (0)'));
      expect(find.text('No completed orders yet.'), findsOneWidget);
      await _tapVisible(tester, find.text('Cancelled (0)'));
      expect(find.text('No cancelled orders.'), findsOneWidget);
      await _tapVisible(tester, find.text('All (2)'));

      // Verify distinct status badges: Pending Payment (COD) vs Received/Pending Prep (Paid)
      expect(find.text('Pending Payment'), findsAtLeastNWidgets(1));
      expect(find.byType(OrderCard), findsNWidgets(2));

      // Verify newest-first ordering (COD order card placed after Paid Pickup appears first)
      final firstCard = tester.widget<OrderCard>(find.byType(OrderCard).first);
      expect(firstCard.order.id, codDeliveryOrderId);

      // Open unpaid Cash order Receipt by tapping its card
      await _tapVisible(
        tester,
        find.byKey(Key('order_card_container_$codDeliveryOrderId')),
      );
      await _pumpFrames(tester, 10);

      expect(find.text('Status: PENDING PAYMENT'), findsOneWidget);
      expect(
        find.text(
          'Payment pending — email receipt will be available once payment is confirmed.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Receipt emailed to'), findsNothing);
      expect(find.text('Complete Payment to Email Receipt'), findsOneWidget);

      // Tap Done -> returns to /orders
      await _tapVisible(tester, find.text('Done'));
      await _pumpFrames(tester, 10);

      // Open paid Stripe order Receipt by tapping its card
      await _tapVisible(
        tester,
        find.byKey(Key('order_card_container_$paidPickupOrderId')),
      );
      await _pumpFrames(tester, 10);

      expect(
        find.textContaining('Receipt emailed to customer@cafego.ph'),
        findsOneWidget,
      );
      expect(find.text('Resend Email Receipt'), findsOneWidget);
      // Pickup orders must NOT show Track Live Order on Receipt
      expect(find.text('Track Live Order'), findsNothing);

      // Click Resend Email Receipt -> Send Receipt
      await _tapVisible(tester, find.text('Resend Email Receipt'));
      await _pumpFrames(tester, 6);
      await _tapVisible(tester, find.text('Send Receipt'));
      await _pumpFrames(tester, 10);
      expect(
        sentSmtpMessages.length,
        2,
        reason: 'Resend Email Receipt must dispatch receipt via Gmail SMTP',
      );

      debugPrint('>>> STEP 3 PASSED: Orders Hierarchy & Honest Receipt State');

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 4 — Staff (Barista KDS): Payment Lock, Prep & Handoff
      // ═══════════════════════════════════════════════════════════════════════
      // Also seed 1 unpaid non-COD order to explicitly verify KDS payment lock
      final unpaidPickupId = await orderRepo.placeOrder(
        const OrderDraft(
          userId: 'customer_uid_1',
          userName: 'Unpaid Test Customer',
          userEmail: 'customer@cafego.ph',
          items: [
            OrderItem(
              itemId: 'espresso-americano',
              name: 'Americano',
              qty: 1,
              unitPrice: 120,
            ),
          ],
          type: OrderType.pickup,
          payment: PaymentMethod.cash,
          paymentStatus: PaymentStatus.unpaid,
          subtotal: 120,
        ),
      );

      authNotifier.switchProfile(staffProfile);
      router.go('/staff');
      await _pumpFrames(tester, 12);

      // 4A. Test payment lock on unpaid pickup order: Start Preparing shows warning SnackBar
      await tester.scrollUntilVisible(
        find.text('Unpaid Test Customer'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await _pumpFrames(tester, 6);
      expect(find.text('Unpaid Test Customer'), findsOneWidget);
      expect(
        find.text('Awaiting Payment — Confirm payment before preparing'),
        findsOneWidget,
      );
      // Tap the Start Preparing button belonging to the unpaid order -> blocked by payment lock!
      await _tapVisible(tester, find.text('Start Preparing').last);
      await _pumpFrames(tester, 6);
      expect(
        find.textContaining('Cannot prepare unpaid order'),
        findsOneWidget,
      );
      // Verify order is STILL received (payment lock held!)
      final stillReceived = await orderRepo.getOrder(unpaidPickupId);
      expect(stillReceived.status, OrderStatus.received);

      // Tap Receive Cash on unpaid pickup order -> Confirm Cash Receipt
      await _tapVisible(tester, find.text('Receive Cash'));
      await _pumpFrames(tester, 8);
      await tester.enterText(
        find.widgetWithText(TextField, 'Cash Tendered / Amount Received (₱)'),
        '200',
      );
      await _pumpFrames(tester, 4);
      await _tapVisible(tester, find.text('Confirm Cash Receipt'));
      await _pumpFrames(tester, 10);

      final unpaidAfterCash = await orderRepo.getOrder(unpaidPickupId);
      expect(unpaidAfterCash.paymentStatus, PaymentStatus.paid);
      // Cancel extra helper order cleanly so analytics counts stay clean for our 2 walkthrough orders
      await orderRepo.cancelOrder(unpaidPickupId);
      await _pumpFrames(tester, 8);

      // Scroll back to top of Staff KDS queue and let toast auto-dismiss (2s)
      await tester.pump(const Duration(seconds: 2));
      await tester.drag(find.byType(ListView).first, const Offset(0, 800));
      await _pumpFrames(tester, 8);

      // 4B. Advance Paid Stripe Pickup Order #1 & COD Delivery Order #2
      await _tapVisible(tester, find.text('Start Preparing'));
      await _pumpFrames(tester, 8);
      await _tapVisible(tester, find.text('Start Preparing'));
      await _pumpFrames(tester, 8);

      // Both orders are now Preparing -> tap Mark as Ready on both
      await _tapVisible(tester, find.text('Mark as Ready'));
      await _pumpFrames(tester, 8);
      await _tapVisible(tester, find.text('Mark as Ready'));
      await _pumpFrames(tester, 8);

      // Now Pickup Order #1 has "Mark as Handed Off", Delivery Order #2 has "Awaiting Rider Pickup"!
      expect(find.text('Awaiting Rider Pickup'), findsOneWidget);
      expect(find.text('Mark as Handed Off'), findsOneWidget);

      // Click "Mark as Handed Off" on Pickup Order #1
      await _tapVisible(tester, find.text('Mark as Handed Off'));
      await _pumpFrames(tester, 10);

      final pickupCompleted = await orderRepo.getOrder(paidPickupOrderId);
      expect(pickupCompleted.status, OrderStatus.completed);
      final deliveryReady = await orderRepo.getOrder(codDeliveryOrderId);
      expect(deliveryReady.status, OrderStatus.ready);

      debugPrint('>>> STEP 4 PASSED: Staff KDS Payment Lock, Prep & Handoff');

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 5 — Rider (Driver): Delivery & COD Receipt Trigger
      // ═══════════════════════════════════════════════════════════════════════
      authNotifier.switchProfile(driverProfile);
      router.go('/driver');
      await _pumpFrames(tester, 12);

      // Driver starts Offline -> tap Online Switch
      expect(find.text('Offline'), findsOneWidget);
      await _tapVisible(tester, find.byType(Switch));
      await _pumpFrames(tester, 10);
      expect(find.text('Online'), findsOneWidget);

      // Ready delivery order automatically appears without admin assignment!
      expect(find.text('Out for Delivery'), findsOneWidget);
      await _tapVisible(tester, find.text('Out for Delivery'));
      await _pumpFrames(tester, 12);

      // Active Delivery cockpit with LiveOrderMap, live travel ETA, Call Customer, Advance Rider GPS, Complete & Collect
      expect(find.byType(LiveOrderMap), findsOneWidget);
      expect(find.textContaining('to customer'), findsOneWidget);
      expect(find.textContaining('+639175550101'), findsOneWidget);
      expect(find.textContaining('+639182223344'), findsOneWidget);

      // Click Call Customer -> verifies tel: uses Call upon arrival phone
      await _tapVisible(tester, find.text('Call Customer'));
      await _pumpFrames(tester, 6);
      expect(launchedUrls, contains('tel:+639175550101'));

      // Check Customer live OrderTrackingScreen ETA before Advance Rider GPS
      authNotifier.switchProfile(customerProfile);
      router.go('/order/$codDeliveryOrderId');
      await _pumpFrames(tester, 12);
      final etaBeforeMove = tester
          .widget<Text>(find.byKey(const Key('tracking_eta_headline')))
          .data!;
      expect(etaBeforeMove, contains('mins'));
      expect(etaBeforeMove, isNot('15–20 mins'));
      expect(find.byKey(const Key('tracking_eta_meta')), findsOneWidget);

      // Switch back to Driver and click Advance Rider GPS -> updates riderLat/riderLng toward customer
      authNotifier.switchProfile(driverProfile);
      router.go('/driver');
      await _pumpFrames(tester, 12);
      final beforeGps = await orderRepo.getOrder(codDeliveryOrderId);
      await _tapVisible(tester, find.text('Advance Rider GPS'));
      await _pumpFrames(tester, 8);
      final afterGps = await orderRepo.getOrder(codDeliveryOrderId);
      expect(afterGps.riderLat, isNotNull);
      expect(afterGps.riderLng, isNotNull);
      expect(
        afterGps.riderLat != beforeGps.riderLat ||
            afterGps.riderLng != beforeGps.riderLng,
        isTrue,
        reason: 'Advance Rider GPS must move rider coordinates toward customer',
      );

      // Verify Customer live ETA updates dynamically as rider gets closer
      authNotifier.switchProfile(customerProfile);
      router.go('/order/$codDeliveryOrderId');
      await _pumpFrames(tester, 12);
      final etaAfterMove = tester
          .widget<Text>(find.byKey(const Key('tracking_eta_headline')))
          .data!;
      int parseMin(String s) =>
          int.tryParse(RegExp(r'^(\d+)').firstMatch(s)?.group(1) ?? '') ?? 0;
      expect(
        parseMin(etaAfterMove),
        lessThanOrEqualTo(parseMin(etaBeforeMove)),
        reason: 'Live ETA should decrease or stay <= as rider moves closer to customer',
      );

      // Return to Driver to complete COD delivery
      authNotifier.switchProfile(driverProfile);
      router.go('/driver');
      await _pumpFrames(tester, 12);

      // Click Complete & Collect -> completes order, marks COD paid, awards stamp, emails receipt
      final smtpBeforeComplete = sentSmtpMessages.length;
      await _tapVisible(tester, find.textContaining('Complete & Collect'));
      await _pumpFrames(tester, 14);

      final codCompleted = await orderRepo.getOrder(codDeliveryOrderId);
      expect(codCompleted.status, OrderStatus.completed);
      expect(codCompleted.paymentStatus, PaymentStatus.paid);
      expect(
        sentSmtpMessages.length,
        smtpBeforeComplete + 1,
        reason: 'Complete & Collect on COD delivery must automatically email receipt',
      );
      expect(
        codCompleted.isReceiptEmailed,
        isTrue,
        reason: 'Firestore order must record receiptSentTo/receiptEmailStatus after COD completion',
      );

      debugPrint('>>> STEP 5 PASSED: Driver Delivery & COD Receipt Trigger');

      // ═══════════════════════════════════════════════════════════════════════
      // STEP 6 — Customer Wrap-Up & Admin Analytics
      // ═══════════════════════════════════════════════════════════════════════
      // Reload customer profile from Firestore before switching back
      final refreshedCustomer = await userRepo.getProfile(customerProfile.uid);
      authNotifier.switchProfile(refreshedCustomer);

      // Open completed COD order tracking screen -> triggers Rating Prompt & claims stamp
      router.go('/order/$codDeliveryOrderId');
      await _pumpFrames(tester, 14);

      expect(find.text('How was your order?'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Add an optional comment...'),
        'Hot coffee and super fast rider!',
      );
      await _pumpFrames(tester, 4);
      await _tapVisible(tester, find.text('Submit Review'));
      await _pumpFrames(tester, 10);

      final rated = await ratingRepo.hasRated(
        orderId: codDeliveryOrderId,
        userId: customerProfile.uid,
      );
      expect(rated, isTrue, reason: 'Customer rating should be saved in Firestore');

      // Verify customer now has 2 loyalty stamps (1 for Paid Pickup + 1 for Completed COD Delivery)
      final finalCustomer = await userRepo.getProfile(customerProfile.uid);
      expect(
        finalCustomer.stamps,
        2,
        reason: 'Both completed orders should award +1 loyalty stamp each',
      );

      // Check Orders tab -> Completed filter -> Reorder button works
      router.go('/orders');
      await _pumpFrames(tester, 12);
      await _tapVisible(tester, find.text('Completed (2)'));
      await _pumpFrames(tester, 8);
      expect(find.text('Reorder'), findsAtLeastNWidgets(1));

      // Open Completed COD Receipt -> verified green "Receipt emailed" banner
      await _tapVisible(
        tester,
        find.byKey(Key('order_card_container_$codDeliveryOrderId')),
      );
      await _pumpFrames(tester, 10);
      expect(
        find.textContaining('Receipt emailed to customer@cafego.ph'),
        findsOneWidget,
      );

      // Go back to Completed orders and click Reorder -> routes to /cart with items restored
      await _tapVisible(tester, find.text('Done'));
      await _pumpFrames(tester, 10);
      await _tapVisible(tester, find.text('Completed (2)'));
      await _pumpFrames(tester, 8);
      await _tapVisible(tester, find.text('Reorder').first);
      await _pumpFrames(tester, 10);
      expect(find.text('Your cart'), findsOneWidget);

      // Switch to Admin -> Analytics tab & OrderDetailsModal
      authNotifier.switchProfile(adminProfile);
      router.go('/admin');
      await _pumpFrames(tester, 12);

      await _tapVisible(tester, find.text('Analytics'));
      await _pumpFrames(tester, 10);

      expect(find.text('Financial Overview'), findsOneWidget);
      expect(find.text('2 completed'), findsOneWidget);

      // Open Orders tab -> tap an order to open OrderDetailsModal
      await _tapVisible(tester, find.text('Orders'));
      await _pumpFrames(tester, 10);
      await _tapVisible(tester, find.byType(OrderCard).first);
      await _pumpFrames(tester, 10);
      expect(find.textContaining('Items Ordered'), findsOneWidget);
      // Close modal, create an unpaid order, open OrderDetailsModal and click "Mark Payment Paid"
      await _tapVisible(tester, find.byIcon(Icons.close_rounded));
      await _pumpFrames(tester, 8);
      final adminUnpaidId = await orderRepo.placeOrder(
        const OrderDraft(
          userId: 'customer_uid_1',
          userName: 'Admin Modal Test',
          userEmail: 'customer@cafego.ph',
          items: [
            OrderItem(
              itemId: 'espresso-americano',
              name: 'Americano',
              qty: 1,
              unitPrice: 120,
            ),
          ],
          type: OrderType.delivery,
          address: 'Cebu IT Park',
          payment: PaymentMethod.cash,
          paymentStatus: PaymentStatus.unpaid,
          subtotal: 120,
          deliveryFee: 45,
        ),
      );
      await _pumpFrames(tester, 10);
      await _tapVisible(tester, find.text('Admin Modal Test'));
      await _pumpFrames(tester, 10);
      expect(find.text('Single-Driver Delivery Queue'), findsOneWidget);
      await _tapVisible(tester, find.text('Mark Payment Paid'));
      await _pumpFrames(tester, 10);
      final adminPaidOrder = await orderRepo.getOrder(adminUnpaidId);
      expect(adminPaidOrder.paymentStatus, PaymentStatus.paid);
      debugPrint('>>> STEP 6 PASSED: Customer Rating, Stamps, Reorder, Receipt, Admin Analytics & OrderDetailsModal');
    },
  );
}
