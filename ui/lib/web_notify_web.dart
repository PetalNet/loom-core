import "dart:js_interop";
import "dart:js_interop_unsafe";

import "package:web/web.dart" as web;

bool get _supported => web.window.has("Notification");

/// "granted", "denied" or "default"; null where the browser has none.
String? notifyPermission() => _supported ? web.Notification.permission : null;

/// Asks the browser; call only from a user's tap. Returns the new state.
Future<String?> requestNotifyPermission() async {
  if (!_supported) return null;
  try {
    return (await web.Notification.requestPermission().toDart).toDart;
  } on Object {
    return notifyPermission();
  }
}

/// The tab is hidden or another window has focus.
bool get tabInBackground => web.document.hidden || !web.document.hasFocus();

/// One notification per room ([tag]): a newer message replaces the older.
/// A click brings the tab forward and runs [onClick].
void showNotice({
  required String title,
  required String body,
  required String tag,
  required void Function() onClick,
}) {
  if (notifyPermission() != "granted") return;
  try {
    final n = web.Notification(
      title,
      web.NotificationOptions(body: body, tag: tag, icon: "icons/Icon-192.png"),
    );
    n.onclick = (web.Event _) {
      web.window.focus();
      n.close();
      onClick();
    }.toJS;
  } on Object {
    // Some browsers (Android Chrome) only allow notifications from a
    // service worker; the tab then stays quiet instead of failing.
  }
}
