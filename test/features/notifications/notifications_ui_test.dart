import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/models/order.dart';
import 'package:orderacoffee/backend/models/user_profile.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/frontend/features/auth/auth_provider.dart';
import 'package:orderacoffee/frontend/features/notifications/notifications_provider.dart';
import 'package:orderacoffee/frontend/features/notifications/notifications_screen.dart';
import 'package:orderacoffee/frontend/widgets/notification_bell_button.dart';

class _TestAuthNotifier extends StateNotifier<AuthState>
    implements AuthNotifier {
  _TestAuthNotifier(UserProfile profile)
      : super(AuthState(profile: profile));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  group('Notifications UI (Bell Badge, Inbox, Read Tracking & Navigation)', () {
    setUp(() {
      NotificationRepository.clearLocalNotificationsForTesting();
    });

    testWidgets(
        'NotificationBellButton shows unread count, opens /notifications, marks read, and navigates to order',
        (tester) async {
      final fakeFs = FakeFirebaseFirestore();
      final notifRepo = NotificationRepository(firestore: fakeFs);
      const cust = UserProfile(
        uid: 'cust_notif_1',
        name: 'Marco',
        email: 'marco@cafego.ph',
        phone: '+63 917 555 1234',
        role: 'customer',
      );

      const order = Order(
        id: 'ord-bell-99',
        userId: 'cust_notif_1',
        userName: 'Marco',
        items: [OrderItem(itemId: 'esp', name: 'Espresso', qty: 1, unitPrice: 120)],
        total: 120,
        type: OrderType.pickup,
        payment: PaymentMethod.card,
        paymentStatus: PaymentStatus.paid,
        status: OrderStatus.received,
      );

      await notifRepo.dispatchOrderEventNotifications(
        order: order,
        eventType: NotificationEventType.orderReceived,
      );
      // Notification belonging to another customer must NOT be visible
      await notifRepo.dispatchOrderEventNotifications(
        order: order.copyWith(id: 'ord-other-88', userId: 'other_cust'),
        eventType: NotificationEventType.orderPreparing,
      );

      final router = GoRouter(
        initialLocation: '/home',
        routes: [
          GoRoute(
            path: '/home',
            builder: (_, __) => const Scaffold(
              body: Center(child: NotificationBellButton()),
            ),
          ),
          GoRoute(
            path: '/notifications',
            builder: (_, __) => const NotificationsScreen(),
          ),
          GoRoute(
            path: '/order/:id',
            builder: (_, state) => Scaffold(
              body: Text('Opened Order ${state.pathParameters['id']}'),
            ),
          ),
        ],
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith((_) => _TestAuthNotifier(cust)),
            notificationRepositoryProvider.overrideWithValue(notifRepo),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pumpAndSettle();

      // Only cust_notif_1's 1 unread notification is counted
      expect(find.text('1'), findsOneWidget);

      await tester.tap(find.byType(NotificationBellButton));
      await tester.pumpAndSettle();

      expect(find.text('Notifications'), findsOneWidget);
      expect(find.textContaining('Order'), findsWidgets);

      // Tapping notification marks read and opens order screen
      await tester.tap(find.textContaining('Received'));
      await tester.pumpAndSettle();

      expect(find.text('Opened Order ord-bell-99'), findsOneWidget);

      final updatedList = await tester.runAsync(() async {
        return notifRepo
            .watchNotificationsForUser(uid: 'cust_notif_1', role: 'customer')
            .first
            .timeout(const Duration(seconds: 5));
      }) as List<AppNotification>;
      expect(updatedList.length, 1);
      expect(updatedList.first.isRead, isTrue);
    });
  });
}
