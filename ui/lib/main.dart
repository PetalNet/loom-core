// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";

import "package:flutter/foundation.dart" show kReleaseMode;
import "package:flutter_local_notifications/flutter_local_notifications.dart";
import "package:flutter_web_plugins/url_strategy.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:shared_preferences/shared_preferences.dart";

import "console.dart";
import "licenses.dart";
import "mock.dart";
import "preview.dart";
import "providers.dart";
import "push.dart";
import "src/app/app.dart";
import "src/app/build_info.dart";
import "src/app/cursors.dart";
import "src/app/splash.dart";
import "src/components/knot/knot.dart";
import "src/shared/cache_seal.dart"
    if (dart.library.js_interop) "src/shared/cache_seal_web.dart";
import "style.dart";

/// Android runs notification actions in a background isolate from here.
@pragma("vm:entry-point")
Future<void> _notificationAction(NotificationResponse r) =>
    notificationAction(r);

Future<void> main(List<String> args) async {
  if (nativeDesktop) CursorBinding();
  WidgetsFlutterBinding.ensureInitialized();
  // Release builds print only the exception; keep what was building and
  // the stack too, so a tester's console says where it broke. On web the
  // whole report is one console entry, not one per line.
  FlutterError.onError = (d) {
    if (!kIsWeb) FlutterError.presentError(d);
    if (kIsWeb || kReleaseMode) {
      consoleError(
        "${d.exceptionAsString()}\n"
        "${d.context?.toDescription() ?? "While running"} (${d.library ?? "Flutter"})\n"
        "${d.stack}",
      );
    }
  };
  // A widget that fails to build shows one muted line in its place, not
  // the grey box Flutter sizes to whatever room it is given, which in the
  // timeline is the whole screen.
  ErrorWidget.builder = (_) => const BuildFailed();
  usePathUrlStrategy();
  registerLicenses();
  // Name the build in every console dump (#10).
  // ignore: avoid_print
  print("Loom $buildLabel");
  // Notifications failing to set up must never keep the app from opening.
  try {
    await initPush(_notificationAction);
  } on Object catch (e) {
    debugPrint("Push setup failed: $e");
  }
  // UnifiedPush starts the engine headless to deliver a push; no UI then.
  if (args.contains("--unifiedpush-bg")) return;
  unawaited(precacheKnot());
  final (settings, seal) = await (
    SharedPreferences.getInstance(),
    openCacheSeal(),
  ).wait;
  void run(MockLoom? session) => runApp(
    // Starting the offline preview runs the app again in a fresh scope.
    ProviderScope(
      key: ObjectKey(session),
      overrides: [
        deviceSettingsProvider.overrideWithValue(settings),
        cacheSealProvider.overrideWithValue(seal),
        if (session != null) ...previewOverrides(session),
      ],
      child: const LoomApp(),
    ),
  );
  preview.addListener(() => run(preview.value));
  run(null);
  Splash.watchPageSplash();
}
