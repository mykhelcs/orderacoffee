import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:orderacoffee/backend/models/app_notification.dart';
import 'package:orderacoffee/backend/repositories/notification_repository.dart';
import 'package:orderacoffee/backend/services/notification_service.dart';
import '../auth/auth_provider.dart';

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

/// Watches new unread Firestore notifications while the app is running and triggers
/// a local OS notification once per notification ID via `flutter_local_notifications`.
final localNotificationWatcherProvider = Provider<void>((ref) {
  final shownIds = <String>{};
  var seededInitial = false;
  String? currentUid;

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
