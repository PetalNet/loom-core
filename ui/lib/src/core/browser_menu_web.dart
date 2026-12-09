import "dart:async";
import "dart:js_interop";

import "package:web/web.dart" as web;

/// Keeps the browser's menu closed for the right-click being pressed now,
/// so Loom's own menu opens alone. Call it on the button's press: browsers
/// send `contextmenu` on press (Linux, macOS) or on release (Windows).
void skipBrowserMenu() {
  late final JSFunction stop;
  late final Timer expire;
  void remove() {
    web.window.removeEventListener("contextmenu", stop, true.toJS);
    expire.cancel();
  }

  stop = (web.Event e) {
    e.preventDefault();
    remove();
  }.toJS;
  web.window.addEventListener("contextmenu", stop, true.toJS);
  // A press that never becomes a menu must not take the next one's.
  expire = Timer(const Duration(seconds: 2), remove);
}
