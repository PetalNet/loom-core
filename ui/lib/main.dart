// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";

import "package:flutter/foundation.dart" show kReleaseMode;
import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_local_notifications/flutter_local_notifications.dart";
import "package:flutter_web_plugins/url_strategy.dart";
import "package:go_router/go_router.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
// The FRB types live under the bridge package src, as in push.dart.
// ignore: implementation_imports
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:shared_preferences/shared_preferences.dart";

import "account.dart";
import "build_info.dart";
import "console.dart";
import "debug.dart";
import "licenses.dart";
import "mock.dart";
import "onboarding.dart";
import "preview.dart";
import "providers.dart";
import "push.dart";
import "shell.dart";
import "splash.dart";
import "src/app/cursors.dart";
import "src/shared/cache_seal.dart"
    if (dart.library.js_interop) "src/shared/cache_seal_web.dart";
import "style.dart";
import "web_notify.dart";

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
  ErrorWidget.builder = (_) => const _BuildFailed();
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

class LoomApp extends HookConsumerWidget {
  const new({super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final router = useMemoized(
      () => GoRouter(
        routes: [
          GoRoute(
            path: "/",
            builder: (_, _) => const _AccountHome(),
            routes: [
              GoRoute(
                path: "room/:id",
                pageBuilder: (_, state) => NoTransitionPage<void>(
                  key: state.pageKey,
                  child: _AccountHome(room: state.pathParameters["id"]),
                ),
              ),
              GoRoute(
                path: "settings",
                builder: (_, _) => const _AccountHome(settings: true),
              ),
            ],
          ),
        ],
        onException: (_, _, router) => router.go("/"),
      ),
    );
    useEffect(() => router.dispose, const []);
    // A tapped notification opens its room (#123).
    useEffect(() {
      void open() {
        final room = tappedRoom.value;
        if (room == null) return;
        tappedRoom.value = null;
        router.go(Uri(pathSegments: ["", "room", room]).toString());
      }

      tappedRoom.addListener(open);
      open();
      unawaited(openLaunchNotification());
      return () => tappedRoom.removeListener(open);
    }, const []);
    return MaterialApp.router(
      routerConfig: router,
      debugShowCheckedModeBanner: false,
      title: "Loom",
      theme: theme(night: false),
      darkTheme: theme(night: true),
      themeMode: ref.watch(preferencesProvider).night
          ? ThemeMode.dark
          : ThemeMode.light,
    );
  }
}

class _AccountHome extends HookConsumerWidget {
  const new({this.room, this.settings = false});
  final String? room;
  final bool settings;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    final session = account.value;
    final actions = ref.read(accountProvider.notifier);
    // A restored session resumes once its first frame is painted: scheduled
    // once per session, not from every build (#287).
    useEffect(() {
      if (session != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => session.resumeAfterPaint(),
        );
      }
      return null;
    }, [session]);
    return account.isLoading
        ? const Splash()
        : session == null
        ? LoginPage(
            live: true,
            initialError: account.hasError
                ? "Couldn't open your saved session. Sign in to continue."
                : null,
            onSession: actions.replace,
            onPreview: () => preview.value = MockLoom(typingDemo: true),
          )
        : settings
        ? SettingsPage(session: session)
        : _Started(key: ObjectKey(session), session: session, room: room);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("room", room))
      ..add(DiagnosticsProperty<bool>("settings", settings));
  }
}

/// Keeps the splash up until the first sync answer, so the inbox never
/// flashes empty while the Matrix client starts.
class _Started extends HookConsumerWidget {
  const new({required this.session, this.room, super.key});
  final LoomSession session;
  final String? room;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final rooms = ref.watch(roomListProvider(session));
    final status = ref.watch(syncStatusProvider(session));
    final missing =
        room != null &&
        status.value == "synced" &&
        rooms.hasValue &&
        !rooms.isLoading &&
        !rooms.requireValue.any((r) => r.id == room);
    useEffect(() {
      if (missing) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (c.mounted && ModalRoute.of(c)?.isCurrent == true) {
            unawaited(GoRouter.of(c).replace<void>("/"));
          }
        });
      }
      return null;
    }, [missing]);
    // Browser notifications (#95): only while the tab is in the background,
    // and only for networks whose Notifications switch is on. `?debug=1`
    // logs which of those gates kept each message quiet.
    final notify = ref.watch(webNotificationsProvider);
    useEffect(() {
      final s = session;
      // The core only watches for notices while someone listens.
      if (!kIsWeb || !(notify || verbose)) return null;
      final sub = s.notices.listen((n) {
        void log(String outcome) => trace("notification ${n.roomId}: $outcome");
        final m = switch (n.preview) {
          final rust.PushPreview_Message m => m,
          _ => null,
        };
        if (m == null) return log("not a message");
        if (!notify) return log("off in Settings");
        if (!tabInBackground) return log("Loom is in front");
        final room = ref
            .read(roomListProvider(session))
            .value
            ?.where((r) => r.id == n.roomId)
            .firstOrNull;
        final network = room == null ? null : networkOf(room.network);
        if (network != null &&
            !ref
                .read(networkOptionsProvider(network))
                .contains(NetworkOption.notifications)) {
          return log("${network.label} notifications are off");
        }
        final (title, body) = noticeText(
          m,
          room: ref.read(roomNameProvider(s, n.roomId)),
          direct: room?.isDirect,
        );
        log(
          showNotice(
                title: title,
                body: body,
                room: n.roomId,
                onClick: () {
                  if (c.mounted) {
                    GoRouter.of(
                      c,
                    ).go(Uri(pathSegments: ["", "room", n.roomId]).toString());
                  }
                },
              ) ??
              "shown",
        );
      });
      return sub.cancel;
      // n is the listener's own parameter, not a field.
      // ignore_keys: n
    }, [notify, session]);
    final failed =
        status.hasError || (status.value?.startsWith("error") ?? false);
    // An empty list before the first sync is not "No chats yet"; once the
    // shell is up it stays up.
    final shown = useRef(false);
    if ((rooms.value?.isNotEmpty ?? false) ||
        (rooms.hasValue && status.value == "synced") ||
        failed) {
      shown.value = true;
    }
    // The unlock step goes first: recovery doesn't need the initial sync,
    // which keeps running behind it.
    return VerifyGate(
      session: session,
      child: AnimatedSwitcher(
        duration: c.motion,
        child: shown.value
            ? Shell(session: session, room: room)
            : Splash(
                status: switch (status.value) {
                  null => "Connecting…",
                  "offline" => "Waiting for the network…",
                  _ => "Syncing conversations…",
                },
              ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(StringProperty("room", room));
  }
}

class _BuildFailed extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext c) {
    final ink = Theme.of(c).colorScheme.onSurfaceVariant;
    return Directionality(
      textDirection: Directionality.maybeOf(c) ?? TextDirection.ltr,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Text.rich(
          TextSpan(
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Icon(Symbols.error_rounded, size: 16, color: ink),
              ),
              const TextSpan(text: " Couldn't show this message"),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 13, color: ink),
        ),
      ),
    );
  }
}
