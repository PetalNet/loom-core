// One console entry per error on web, instead of debugPrint's line per
// call (Eli 12-08). Other platforms print it once.
export "console_stub.dart" if (dart.library.js_interop) "console_web.dart";
