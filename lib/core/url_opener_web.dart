import 'dart:js_interop';
import 'package:flutter/widgets.dart';

@visibleForTesting
Future<bool> Function(String url)? externalUrlLauncherOverride;

@JS('window.open')
external JSAny? _jsWindowOpen(String url, String target);

@JS('window.location.assign')
external void _jsLocationAssign(String url);

@JS('document.createElement')
external _JsAnchorElement _jsCreateElement(String tagName);

extension type _JsAnchorElement(JSObject _) implements JSObject {
  external set href(String value);
  external set rel(String value);
  external void click();
}

/// Opens an external [url] in the browser.
///
/// For `tel:` and `mailto:` links, triggers a detached anchor click so the
/// current web app tab never navigates away or redirects to another portal.
Future<bool> openExternalUrl(String url, {bool newTab = true}) async {
  final clean = url.trim();
  if (clean.isEmpty) return false;
  if (externalUrlLauncherOverride != null) {
    return externalUrlLauncherOverride!(clean);
  }
  try {
    final lower = clean.toLowerCase();
    if (lower.startsWith('tel:') || lower.startsWith('mailto:')) {
      final anchor = _jsCreateElement('a');
      anchor.href = clean;
      anchor.rel = 'noopener noreferrer';
      anchor.click();
      return true;
    }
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
