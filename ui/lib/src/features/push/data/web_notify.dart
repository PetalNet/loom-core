// The browser's Notification API for messages that arrive while the Loom
// tab is open but not in front (#95). Other platforms have no equivalent
// here: Android notifications come from push.dart.
export "web_notify_stub.dart"
    if (dart.library.js_interop) "web_notify_web.dart";
