abstract class AppException implements Exception {
  const AppException(this.message, [this.code]);
  final String message;
  final String? code;

  @override
  String toString() => code != null ? '$runtimeType ($code): $message' : '$runtimeType: $message';
}

class AuthFailure extends AppException {
  const AuthFailure(super.message, [super.code]);
}

class ValidationFailure extends AppException {
  const ValidationFailure(super.message, [super.code]);
}

class NotFoundFailure extends AppException {
  const NotFoundFailure(super.message, [super.code]);
}

class OrderStateFailure extends AppException {
  const OrderStateFailure(super.message, [super.code]);
}

class PermissionFailure extends AppException {
  const PermissionFailure(super.message, [super.code]);
}

/// Unwraps Flutter Web boxed Future errors (`Error: Dart exception thrown from converted Future...`).
Object unwrapBoxedError(Object error) {
  var current = error;
  for (var i = 0; i < 3; i++) {
    final text = current.toString();
    if (!text.contains('Dart exception thrown from converted Future')) {
      return current;
    }
    try {
      final dynamic dyn = current;
      final dynamic inner = dyn.error;
      if (inner != null && !identical(inner, current)) {
        current = inner as Object;
        continue;
      }
    } catch (_) {}
    break;
  }
  return current;
}

/// Formats any caught error cleanly for user-facing banners and snackbars.
String formatErrorMessage(Object error) {
  final unwrapped = unwrapBoxedError(error);
  if (unwrapped is AppException) return unwrapped.message;
  final text = unwrapped.toString();
  if (text.contains('permission-denied') || text.contains('PERMISSION_DENIED')) {
    return 'Firestore permission denied. Update Firebase Security Rules for orders and menu.';
  }
  if (text.contains('Dart exception thrown from converted Future')) {
    return 'Unable to complete the database transaction. Please try again.';
  }
  return text;
}
