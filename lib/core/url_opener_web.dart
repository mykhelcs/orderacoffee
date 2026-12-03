import 'dart:js_interop';
import 'package:flutter/widgets.dart';

@visibleForTesting
Future<bool> Function(String url)? externalUrlLauncherOverride;

@JS('window.open')
external JSAny? _jsWindowOpen(String url, String target);

@JS('window.location.assign')
external void _jsLocationAssign(String url);

/// Opens an external [url] in the browser (new tab by default, falling back to
/// same-tab navigation if a popup blocker intercepts `window.open`).
Future<bool> openExternalUrl(String url, {bool newTab = true}) async {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  if (externalUrlLauncherOverride != null) {
    return externalUrlLauncherOverride!(clean);
  }
  try {
    if (newTab) {
      final win = _jsWindowOpen(clean, '_blank');
      if (win != null) return true;
      _jsLocationAssign(clean);
      return true;
    }
    _jsLocationAssign(clean);
    return true;
  } catch (_) {
    return false;
  }
}
