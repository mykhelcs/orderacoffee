import 'dart:async';
import 'dart:ui';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'backend/config/firebase_options.dart';
import 'backend/repositories/order_repository.dart';
import 'backend/services/cloudinary_service.dart';
import 'backend/services/notification_service.dart';
import 'backend/services/smtp_config.dart';
import 'backend/services/stripe_service.dart';
import 'frontend/features/auth/auth_provider.dart';
import 'frontend/features/notifications/notifications_provider.dart';
import 'frontend/navigation/router.dart';
import 'frontend/theme/theme.dart';
import 'frontend/widgets/main_shell.dart';

@pragma('vm:entry-point')
Future<void> _firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  } catch (_) {}
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SmtpConfig.loadPlatformDefaults();
  await StripeConfig.loadPlatformDefaults();
  await CloudinaryConfig.loadPlatformDefaults();
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
    if (!kIsWeb) {
      FirebaseMessaging.onBackgroundMessage(
        _firebaseMessagingBackgroundHandler,
      );
    }
    try {
      FirebaseFirestore.instance.settings = const Settings(
        persistenceEnabled: true,
        cacheSizeBytes: Settings.CACHE_SIZE_UNLIMITED,
      );
    } catch (_) {}
    // Automatic background synchronization for pending local orders
    unawaited(OrderRepository().syncPendingOrdersToFirestore());
    OrderRepository.startPeriodicAutoSync();
  } catch (e) {
    debugPrint('Firebase initialization error: $e');
  }

  try {
    await NotificationService.initialize();
  } catch (e) {
    debugPrint('NotificationService initialization error: $e');
  }

  runApp(const ProviderScope(child: CafeGoApp()));
}

class CafeGoApp extends ConsumerStatefulWidget {
  const CafeGoApp({super.key});

  @override
  ConsumerState<CafeGoApp> createState() => _CafeGoAppState();
}

class _CafeGoAppState extends ConsumerState<CafeGoApp> {
  StreamSubscription<RemoteMessage>? _fcmOpenedSub;
  bool _checkedInitialMessage = false;

  @override
  void dispose() {
    _fcmOpenedSub?.cancel();
    super.dispose();
  }

  void _routeFromOrderPayload(GoRouter router, String payload) {
    final clean = payload.trim();
    if (clean.isEmpty || clean.startsWith('loyalty_milestone_')) return;
    final role = (ref.read(authProvider).profile?.role ?? 'customer')
        .trim()
        .toLowerCase();
    if (role == 'customer') {
      router.go('/order/$clean');
    } else {
      router.push('/notifications');
    }
  }

  void _wirePushOpenHandlers(GoRouter router) {
    if (_checkedInitialMessage || kIsWeb || Firebase.apps.isEmpty) return;
    _checkedInitialMessage = true;
    try {
      FirebaseMessaging.instance.getInitialMessage().then((msg) {
        final orderId = msg?.data['orderId'] as String?;
        if (orderId != null && orderId.isNotEmpty) {
          _routeFromOrderPayload(router, orderId);
        }
      });
      _fcmOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen((msg) {
        final orderId = msg.data['orderId'] as String?;
        if (orderId != null && orderId.isNotEmpty) {
          _routeFromOrderPayload(router, orderId);
        }
      });
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final themeMode = ref.watch(themeModeProvider);
    ref.watch(localNotificationWatcherProvider);
    _wirePushOpenHandlers(router);
    NotificationService.onNotificationTapHandler =
        (payload) => _routeFromOrderPayload(router, payload);

    return MaterialApp.router(
      title: 'CafeGO',
      debugShowCheckedModeBanner: false,
      scaffoldMessengerKey: foregroundNotificationMessengerKey,
      scrollBehavior: const MaterialScrollBehavior().copyWith(
        dragDevices: {
          PointerDeviceKind.touch,
          PointerDeviceKind.mouse,
          PointerDeviceKind.trackpad,
          PointerDeviceKind.stylus,
        },
      ),
      theme: appLightTheme,
      darkTheme: appDarkTheme,
      themeMode: themeMode,
      routerConfig: router,
    );
  }
}
