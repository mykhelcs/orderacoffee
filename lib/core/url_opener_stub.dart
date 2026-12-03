import 'dart:io' show Platform, Process;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Optional test override to verify external URLs (`tel:` / Google Maps) in widget tests.
@visibleForTesting
Future<bool> Function(String url)? externalUrlLauncherOverride;

const MethodChannel _externalLauncherChannel =
    MethodChannel('orderacoffee/external_launcher');

bool get _isTestEnvironment {
  try {
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    return bindingName.contains('TestWidgetsFlutterBinding') ||
        bindingName.contains('AutomatedTestWidgetsFlutterBinding');
  } catch (_) {
    return true;
  }
}

/// Opens an external [url] using Android intents or host OS launcher on desktop.
Future<bool> openExternalUrl(String url, {bool newTab = true}) async {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  if (externalUrlLauncherOverride != null) {
    return externalUrlLauncherOverride!(clean);
  }
  if (_isTestEnvironment) return false;
  try {
    if (Platform.isAndroid) {
      final opened = await _externalLauncherChannel.invokeMethod<bool>(
        'openExternalUrl',
        {'url': clean},
      );
      return opened ?? false;
    }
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
