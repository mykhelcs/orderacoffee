import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/services/notification_service.dart';
import '../auth/auth_provider.dart';

/// Auto-dismiss timeout for in-app foreground notification banners.
const Duration foregroundNotificationDuration = Duration(seconds: 3);

/// Shared messenger key so live foreground notification alerts appear across Web and Mobile.
final GlobalKey<ScaffoldMessengerState> foregroundNotificationMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

final notificationRepositoryProvider = Provider<NotificationRepository>((ref) {
  return NotificationRepository(
    userRepository: ref.watch(userRepositoryProvider),
  );
});

final notificationsStreamProvider =
    StreamProvider<List<AppNotification>>((ref) {
  final profile = ref.watch(authProvider).profile;
  final uid = profile?.uid.trim() ?? '';
  final role = profile?.role.trim().toLowerCase() ?? 'customer';
  if (uid.isEmpty) return Stream.value(const []);
  return ref
      .watch(notificationRepositoryProvider)
      .watchNotificationsForUser(uid: uid, role: role);
});

final unreadNotificationCountProvider = Provider<int>((ref) {
  final items = ref.watch(notificationsStreamProvider).valueOrNull ?? const [];
  return items.where((n) => !n.isRead).length;
});

/// Watches new unread Firestore notifications while the app is running and shows
/// a foreground in-app banner plus an OS local notification (on mobile).
final localNotificationWatcherProvider = Provider<void>((ref) {
  final shownIds = <String>{};
  var seededInitial = false;
  String? currentUid;
  Timer? dismissTimer;

  ref.onDispose(() {
    dismissTimer?.cancel();
    dismissTimer = null;
  });

  ref.listen<AsyncValue<List<AppNotification>>>(
    notificationsStreamProvider,
    (prev, next) {
      final profileUid = ref.read(authProvider).profile?.uid;
      if (profileUid != currentUid) {
        currentUid = profileUid;
        shownIds.clear();
        seededInitial = false;
      }

      final list = next.valueOrNull;
      if (list == null) return;

      if (!seededInitial) {
        for (final n in list) {
          shownIds.add(n.id);
        }
        seededInitial = true;
        return;
      }

      for (final n in list) {
        if (!n.isRead && !shownIds.contains(n.id)) {
          shownIds.add(n.id);

          final messenger = foregroundNotificationMessengerKey.currentState;
          if (messenger != null) {
            final isCancelOrFail =
                n.type == NotificationEventType.orderCancelled ||
                n.type == NotificationEventType.paymentFailed ||
                n.type == NotificationEventType.refundFailed;
            dismissTimer?.cancel();
            messenger.hideCurrentSnackBar();
            final snackController = messenger.showSnackBar(
              SnackBar(
                behavior: SnackBarBehavior.floating,
                dismissDirection: DismissDirection.horizontal,
                backgroundColor:
                    isCancelOrFail ? Colors.redAccent.shade700 : null,
                duration: foregroundNotificationDuration,
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      n.title,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    if (n.message.isNotEmpty)
                      Text(
                        n.message,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
                action: n.orderId.isNotEmpty
                    ? SnackBarAction(
                        label: 'View',
                        textColor: Colors.white,
                        onPressed: () {
                          dismissTimer?.cancel();
                          NotificationService.onNotificationTapHandler
                              ?.call(n.orderId);
                        },
                      )
                    : null,
              ),
            );
            // Explicitly close after 3s because Material 3 SnackBars with an
            // action button otherwise persist indefinitely until dismissed.
            final activeTimer = Timer(foregroundNotificationDuration, () {
              try {
                snackController.close();
              } catch (_) {}
            });
            dismissTimer = activeTimer;
            snackController.closed.whenComplete(() {
              if (identical(dismissTimer, activeTimer)) {
                activeTimer.cancel();
                dismissTimer = null;
              }
            });
          }

          if (kIsWeb) continue;
          try {
            NotificationService.showLocalNotification(
              id: n.id.hashCode & 0x7fffffff,
              title: n.title,
              body: n.message,
              payload: n.orderId,
            );
          } catch (_) {}
        }
      }
    },
  );
});
