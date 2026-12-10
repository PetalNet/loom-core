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

/// The notifications still open per room, so opening or reading the room
/// clears them.
final _open = <String, List<web.Notification>>{};

/// Every message gets its own notification, tagged with [tag] (its event
/// ID): Firefox has no `renotify`, so a reused per-room tag would replace
/// the last one without alerting (Eli's missed Homelab message, 12-08),
/// while the same event shown again, say by a second tab, replaces its
/// first notification instead of adding one. A click brings the tab
/// forward, closes the room's notifications and runs [onClick]. Returns why
/// the browser showed nothing, or null once it has.
String? showNotice({
  required String title,
  required String body,
  required String room,
  required String tag,
  required void Function() onClick,
}) {
  if (notifyPermission() case final p when p != "granted") {
    return "browser permission is ${p ?? "unsupported"}";
  }
  try {
    final n = web.Notification(
      title,
      web.NotificationOptions(
        body: body,
        tag: tag,
        icon: "icons/Icon-192.png",
      ),
    );
    (_open[room] ??= []).add(n);
    n.onclose = (web.Event _) {
      _open[room]?.remove(n);
    }.toJS;
    n.onclick = (web.Event _) {
      web.window.focus();
      closeNotices(room);
      onClick();
    }.toJS;
    return null;
  } on Object catch (e) {
    // Some browsers (Android Chrome) only allow notifications from a
    // service worker; the tab then stays quiet instead of failing.
    return "browser refused: $e";
  }
}

/// Closes [room]'s open notifications, once it's been opened or read.
void closeNotices(String room) {
  for (final n in _open.remove(room) ?? const <web.Notification>[]) {
    n.close();
  }
}
