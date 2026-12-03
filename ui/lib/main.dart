// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:shared_preferences/shared_preferences.dart";

import "account.dart";
import "onboarding.dart";
import "providers.dart";
import "push.dart";
import "shell.dart";
import "splash.dart";
import "style.dart";
import "verify_sheet.dart";

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // Notifications failing to set up must never keep the app from opening.
  try {
    await initPush();
  } on Object catch (e) {
    debugPrint("Push setup failed: $e");
  }
  // UnifiedPush starts the engine headless to deliver a push; no UI then.
  if (args.contains("--unifiedpush-bg")) return;
  await precacheKnot();
  final settings = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [deviceSettingsProvider.overrideWithValue(settings)],
      child: const LoomApp(),
    ),
  );
}

class LoomApp extends ConsumerWidget {
  const new({super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final account = ref.watch(accountProvider);
    final session = account.value;
    final actions = ref.read(accountProvider.notifier);
    return MaterialApp(
      key: ObjectKey(session),
      debugShowCheckedModeBanner: false,
      title: "Loom",
      theme: theme(night: false),
      darkTheme: theme(night: true),
      themeMode: ref.watch(preferencesProvider).night
          ? ThemeMode.dark
          : ThemeMode.light,
      home: account.isLoading
          ? const Splash()
          : session == null
          ? LoginPage(
              live: true,
              initialError: account.hasError
                  ? "Could not restore this device session."
                  : null,
              onSession: actions.replace,
              onPreview: actions.preview,
            )
          : _Started(session: session),
    );
  }
}

/// Keeps the splash up until the first sync answer, so the inbox never
/// flashes empty while the Matrix client starts.
class _Started extends HookConsumerWidget {
  const new({required this.session});
  final LoomSession session;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final rooms = ref.watch(roomListProvider(session));
    final status = ref.watch(syncStatusProvider(session));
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
    return AnimatedSwitcher(
      duration: motion(c),
      child: shown.value
          ? IncomingVerification(
              session: session,
              child: VerifyGate(
                session: session,
                child: Shell(session: session),
              ),
            )
          : Splash(
              status: switch (status.value) {
                null => "Connecting…",
                "offline" => "Waiting for the network…",
                _ => "Syncing conversations…",
              },
            ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}
