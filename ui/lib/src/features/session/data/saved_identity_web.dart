import "dart:convert";
import "dart:js_interop";

import "package:web/web.dart" as web;

Map<String, Object?>? _saved() {
  try {
    final raw = web.window.localStorage.getItem("loom/session.json");
    return raw == null ? null : jsonDecode(raw) as Map<String, Object?>;
  } on Object {
    return null;
  }
}

/// Select the Riverpod cache for the current session, never a previous login.
String? savedUserId() => _saved()?["user_id"] as String?;

/// This device's ID from the saved session record, readable before the core
/// starts, so a remembered verification needn't wait for it (#13).
String? savedDeviceId() => _saved()?["device_id"] as String?;

void Function() onPageExit(void Function() save) {
  final hide = ((web.Event _) => save()).toJS;
  final visibility = ((web.Event _) {
    if (web.document.hidden) save();
  }).toJS;
  web.window.addEventListener("pagehide", hide);
  web.document.addEventListener("visibilitychange", visibility);
  return () {
    web.window.removeEventListener("pagehide", hide);
    web.document.removeEventListener("visibilitychange", visibility);
  };
}
