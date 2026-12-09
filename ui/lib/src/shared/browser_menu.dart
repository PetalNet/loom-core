// The browser's own right-click menu, kept for selected text and skipped
// where Loom opens its own menu instead.
export "browser_menu_stub.dart"
    if (dart.library.js_interop) "browser_menu_web.dart";
