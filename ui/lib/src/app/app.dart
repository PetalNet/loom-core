import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";
import "package:go_router/go_router.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
// The FRB types live under the bridge package src, as in push.dart.
// ignore: implementation_imports
import "package:loom_spike/src/rust/api/loom.dart" as rust;

import "../../account.dart";
import "../../debug.dart";
import "../../mock.dart";
import "../../onboarding.dart";
import "../../preview.dart";
import "../../providers.dart";
import "../../push.dart";
import "../../style.dart";
import "../../web_notify.dart";
import "shell.dart";
import "splash.dart";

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
    // Browser notifications (#95): only while the tab is in the background,
    // and only for networks whose Notifications switch is on. `?debug=1`
    // logs which of those gates kept each message quiet. This listens here,
    // once: an open room's route stacks a second home page under it, and a
    // listener in each showed every message twice.
    final session = ref.watch(accountProvider).value;
    final notify = ref.watch(webNotificationsProvider);
    useEffect(() {
      final s = session;
      // The core only watches for notices while someone listens. Off the
      // web the switch stays off and showNotice shows nothing.
      if (s == null || !(notify || verbose)) return null;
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
            .read(roomListProvider(s))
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
                tag: n.eventId,
                onClick: () => router.go(
                  Uri(pathSegments: ["", "room", n.roomId]).toString(),
                ),
              ) ??
              "shown",
        );
      });
      return sub.cancel;
      // n is the listener's own parameter, not a field.
      // ignore_keys: n
    }, [notify, session]);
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

class BuildFailed extends StatelessWidget {
  const new({super.key});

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
