/// Cross-platform helper for routing customers to external checkout URLs (e.g. PayMongo).
library;

export 'url_opener_stub.dart'
    if (dart.library.js_interop) 'url_opener_web.dart';
