import "dart:convert";
import "dart:js_interop";

import "package:web/web.dart" as web;

/// Select the Riverpod cache for the current session, never a previous login.
String? savedUserId() {
  try {
    final raw = web.window.localStorage.getItem("loom/session.json");
    if (raw == null) return null;
    return (jsonDecode(raw) as Map<String, Object?>)["user_id"] as String?;
  } on Object {
    return null;
  }
}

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
