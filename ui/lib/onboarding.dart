// After sign-in: unlock encrypted history before the inbox. Verify with
// another of the account's devices (one broadcast to all of them, emoji in
// verify_sheet.dart), else the recovery key, else skip for now.
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "live.dart";
import "providers.dart";
import "splash.dart";
import "style.dart";
import "verify_sheet.dart";

/// Shows [child] once this device is verified or the user skipped; until
/// then, the verify step.
class VerifyGate extends HookConsumerWidget {
  const new({required this.session, required this.child, super.key});
  final LoomSession session;
  final Widget child;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final s = session;
    final store = ref.watch(deviceSettingsProvider);
    final key = "onboarding.verify.${s.userId()}";
    final done = useState(s is! LiveSession || (store?.getBool(key) ?? false));
    final checked = useMemoized(
      () => s is LiveSession && !done.value
          ? s.e2EeStatus().then((v) => v.deviceVerified, onError: (_) => false)
          : Future.syncValue(true),
      [s],
    );
    final verified = useFuture(checked);
    Future<void> finish() async {
      await store?.setBool(key, true);
      done.value = true;
    }

    if (done.value || verified.data == true) return child;
    if (!verified.hasData) return const Splash();
    return _VerifyStep(session: s as LiveSession, onDone: finish);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}

class _VerifyStep extends HookWidget {
  const new({required this.session, required this.onDone});
  final LiveSession session;
  final Future<void> Function() onDone;

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    final useKey = useState(false);
    final keyField = useTextEditingController();
    final busy = useState(false);
    final error = useState<String?>(null);

    Future<void> recover() async {
      if (busy.value || keyField.text.trim().isEmpty) return;
      busy.value = true;
      error.value = null;
      try {
        await session.recover(recoveryKey: keyField.text.trim());
        await onDone();
      } on Object {
        error.value = "That key didn't work. Check it and try again.";
      } finally {
        if (c.mounted) busy.value = false;
      }
    }

    Widget pad(List<Widget> children) => Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: children,
      ),
    );
    final stadium = FilledButton.styleFrom(
      shape: const StadiumBorder(),
      minimumSize: const Size(0, 48),
    );

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                const SizedBox(height: 32),
                const Center(child: Knot(size: 72)),
                const SizedBox(height: 20),
                Text(
                  "Unlock your messages",
                  textAlign: TextAlign.center,
                  style: type(24, FontWeight.w500, cs.onSurface),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(32, 6, 32, 0),
                  child: Text(
                    "Confirm it's you so Loom can read your encrypted chats.",
                    textAlign: TextAlign.center,
                    style: type(14, FontWeight.w400, cs.onSurfaceVariant),
                  ),
                ),
                SettingsGroup("Verify with another device", [
                  pad([
                    FilledButton(
                      style: stadium,
                      onPressed: busy.value
                          ? null
                          : () async {
                              if (await showVerification(c, session)) {
                                await onDone();
                              }
                            },
                      child: const Text("Verify with another device"),
                    ),
                    Text(
                      "Open Beeper or Loom on a device where you're signed in "
                      "and accept the request there. No device IDs needed.",
                      style: type(13, FontWeight.w400, cs.onSurfaceVariant),
                    ),
                  ]),
                ]),
                SettingsGroup("Or use your recovery key", [
                  if (!useKey.value)
                    SettingsRow(
                      "Use recovery key",
                      detail: "The key you saved when you set up Beeper",
                      onTap: () => useKey.value = true,
                    )
                  else
                    pad([
                      TextField(
                        controller: keyField,
                        style: figures,
                        enabled: !busy.value,
                        autofocus: true,
                        obscureText: true,
                        autocorrect: false,
                        enableSuggestions: false,
                        onSubmitted: (_) => recover(),
                        decoration: InputDecoration(
                          hintText: "Recovery key",
                          errorText: error.value,
                          fillColor: cs.surfaceContainerHighest,
                        ),
                      ),
                      FilledButton(
                        style: stadium,
                        onPressed: busy.value ? null : recover,
                        child: Text(busy.value ? "Unlocking…" : "Unlock"),
                      ),
                    ]),
                ]),
                const SizedBox(height: 16),
                Center(
                  child: TextButton(
                    onPressed: busy.value ? null : onDone,
                    child: const Text("Skip for now"),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Text(
                    "You can do this later in Settings › Device verification.",
                    textAlign: TextAlign.center,
                    style: type(12, FontWeight.w400, cs.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LiveSession>("session", session))
      ..add(ObjectFlagProperty<Future<void> Function()>.has("onDone", onDone));
  }
}
