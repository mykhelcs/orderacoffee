import 'dart:io' show Platform, Process;
import 'package:flutter/widgets.dart';

bool get _isTestEnvironment {
  try {
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    return bindingName.contains('TestWidgetsFlutterBinding') ||
        bindingName.contains('AutomatedTestWidgetsFlutterBinding');
  } catch (_) {
    return true;
  }
}

/// Opens an external [url] using the host OS browser on desktop platforms.
/// Returns `false` safely in test environments or unsupported mobile fallbacks.
Future<bool> openExternalUrl(String url, {bool newTab = true}) async {
  final clean = url.trim();
  if (clean.isEmpty || _isTestEnvironment) return false;
  try {
    if (Platform.isWindows) {
      await Process.start('cmd', ['/c', 'start', '', clean]);
      return true;
    } else if (Platform.isMacOS) {
      await Process.start('open', [clean]);
      return true;
    } else if (Platform.isLinux) {
      await Process.start('xdg-open', [clean]);
      return true;
    }
  } catch (_) {}
  return false;
}
