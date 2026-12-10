// After sign-in: unlock encrypted history before the inbox. Verify with
// another of the account's devices (one broadcast to all of them, emoji in
// verify_sheet.dart), else the recovery key, else skip for now.
import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "../../../../providers.dart";
import "../../../../style.dart";
import "../../../app/splash.dart";
import "../../../components/knot/knot.dart";
import "../../session/data/saved_identity.dart"
    if (dart.library.js_interop) "../../session/data/saved_identity_web.dart";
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
    final dismissed = useState<LoomSession?>(null);
    final checked = useMemoized(
      () => s.verification != null ? s.e2EeStatus() : null,
      [s],
    );
    final status = useFuture(checked, preserveState: false);
    // The saved session record names this device before the core answers,
    // so a device already verified or skipped opens straight to the inbox
    // (#13).
    final saved = useMemoized(
      () => savedUserId() == s.userId() ? savedDeviceId() : null,
      [s],
    );
    final device = status.data?.deviceId ?? saved;
    final key = device == null || device.isEmpty
        ? null
        : "onboarding.verify.${s.userId()}.$device";
    Future<void> remember() async {
      if (key == null || store == null || store.getBool(key) == true) return;
      try {
        await store.setBool(key, true);
      } on Object catch (e) {
        debugPrint("Could not remember verification onboarding: $e");
      }
    }
    useEffect(() {
      if (status.data?.deviceVerified == true || dismissed.value == s) {
        unawaited(remember());
      }
      return null;
      // remember is a new closure every build; key and store are what it
      // reads, so they stay.
      // ignore_keys: remember, key, store
    }, [s, key, store, status.data, dismissed.value]);
    final verification = s.verification;
    if (verification == null) return child;
    Future<void> finish() async {
      if (c.mounted) dismissed.value = s;
    }

    final skip = dismissed.value == s || status.hasError ||
        status.data?.deviceVerified == true || (key != null && store?.getBool(key) == true);
    return IncomingVerification(
      key: ObjectKey(s),
      session: s,
      onVerified: finish,
      child: skip ? child : !status.hasData ? const Splash() : _VerifyStep(session: s, verification: verification, onDone: finish),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}

class _VerifyStep extends HookWidget {
  const new({required this.session, required this.verification, required this.onDone});
  final LoomSession session;
  final DeviceVerification verification;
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
      } on Object {
        if (c.mounted) error.value = "That key didn't work. Check it and try again.";
        return;
      } finally {
        if (c.mounted) busy.value = false;
      }
      if (c.mounted) await onDone();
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
                              if (await c.showVerification(verification) && c.mounted) {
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
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<DeviceVerification>("verification", verification))
      ..add(ObjectFlagProperty<Future<void> Function()>.has("onDone", onDone));
  }
}
