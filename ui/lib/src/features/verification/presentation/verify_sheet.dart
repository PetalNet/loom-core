import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";

import "../../../../style.dart";
import "../../../shared/debug.dart";

extension VerificationSheet on BuildContext {
  /// Verifies this device with another of the account's devices, in a stock3
  /// sheet: waiting, the seven emoji to compare, then done. The flow is a
  /// request this device sent (to every device) or one it received.
  /// Returns true when the device ended up verified.
  Future<bool> showVerification(
    DeviceVerification verification, {
    String? incoming,
  }) async =>
      await showModalBottomSheet<bool>(
        context: this,
        showDragHandle: true,
        isScrollControlled: true,
        isDismissible: false,
        useRootNavigator: true,
        builder: (_) => _VerifySheet(verification: verification, incoming: incoming),
      ) ??
      false;
}

/// Asks the user about requests from their other devices while Loom is
/// open; accepting opens the same sheet.
class IncomingVerification extends HookWidget {
  const new({required this.session, required this.onVerified, required this.child, super.key});
  final LoomSession session;
  final Future<void> Function() onVerified;
  final Widget child;

  @override
  Widget build(BuildContext c) {
    final s = session;
    // The newest callback, without restarting the timer when it changes.
    final verified = useRef(onVerified)..value = onVerified;
    useEffect(() {
      final v = s.verification;
      if (v == null) return null;
      var open = false;
      final t = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (open || !c.mounted) return;
        final String? flow;
        try {
          flow = await v.incomingVerification();
        } on Object {
          return;
        }
        if (flow == null || !c.mounted || open) return;
        open = true;
        if (await c.showVerification(v, incoming: flow) && c.mounted) {
          await verified.value();
        }
        open = false;
      });
      return t.cancel;
      // verified is a ref, the same object every build.
      // ignore_keys: verified
    }, [s]);
    return child;
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(ObjectFlagProperty<Future<void> Function()>.has("onVerified", onVerified));
  }
}

class _VerifySheet extends HookWidget {
  const new({required this.verification, this.incoming});
  final DeviceVerification verification;
  final String? incoming;

  @override
  Widget build(BuildContext c) {
    final v = verification;
    final flow = useState<String?>(incoming);
    final snap = useState<VerificationSnapshot?>(null);
    final error = useState<String?>(null);
    final busy = useState(false);
    // Only steps that need no judgement advance by themselves; the match
    // is always the person's call.
    final started = useRef(false);

    Future<void> act(VerificationAction a) async {
      if (flow.value case final f?) {
        busy.value = true;
        try {
          await v.verificationAction(flowId: f, action: a);
        } on Object catch (e) {
          trace("verification: $e");
          error.value = "Verification stopped. Try again.";
        } finally {
          busy.value = false;
        }
      }
    }

    useEffect(() {
      var live = true;
      Future<void> tick() async {
        try {
          flow.value ??= await v.requestSelfVerification();
          final next = await v.verificationState(flowId: flow.value!);
          if (!live) return;
          snap.value = next;
          if (next.state == "ready" && !started.value) {
            started.value = true;
            await act(VerificationAction.start);
          } else if (next.state == "sas" &&
              next.emoji.isEmpty &&
              next.decimals == null) {
            await act(VerificationAction.acceptSas);
          }
        } on Object catch (e) {
          trace("verification: $e");
          if (live) {
            error.value = e.toString().contains("no cross-signing")
                ? "Set up encryption on another device first."
                : "Couldn't reach your other devices.";
          }
        }
      }

      unawaited(tick());
      final t = Timer.periodic(const Duration(seconds: 1), (_) {
        if (error.value == null &&
            !["done", "cancelled"].contains(snap.value?.state)) {
          unawaited(tick());
        }
      });
      return () {
        live = false;
        t.cancel();
      };
      // One polling loop for the sheet's life: it reads flow, snap and error
      // through their notifiers on each tick, and v never changes.
      // ignore_keys: act, error.value, flow.value, snap.value, v
    }, const []);

    final cs = Theme.of(c).colorScheme;
    final state = snap.value?.state;
    final emoji = snap.value?.emoji ?? const [];
    final names = snap.value?.emojiNames ?? const [];

    Widget header(IconData icon, String title, String line, {Color? tint}) =>
        Column(
          children: [
            Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHigh,
                shape: BoxShape.circle,
              ),
              child: Icon(icon, size: 40, color: tint ?? cs.onSurface),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: type(22, FontWeight.w500, cs.onSurface),
            ),
            const SizedBox(height: 6),
            Text(
              line,
              textAlign: TextAlign.center,
              style: type(14, FontWeight.w400, cs.onSurfaceVariant),
            ),
          ],
        );

    Widget pill(String label, VoidCallback? onPressed, {bool tonal = false}) =>
        SizedBox(
          height: 48,
          child: tonal
              ? FilledButton.tonal(
                  onPressed: onPressed,
                  style: FilledButton.styleFrom(shape: const StadiumBorder()),
                  child: Text(label),
                )
              : FilledButton(
                  onPressed: onPressed,
                  style: FilledButton.styleFrom(shape: const StadiumBorder()),
                  child: Text(label),
                ),
        );

    final List<Widget> body;
    if (error.value case final message?) {
      body = [
        header(Symbols.error_rounded, "Not verified", message, tint: cs.error),
        pill("Close", () => Navigator.pop(c, false), tonal: true),
      ];
    } else if (state == "done") {
      body = [
        header(
          Symbols.verified_user_rounded,
          "Device verified",
          "This session can now read your encrypted chats.",
          tint: cs.primary,
        ),
        pill("Done", () => Navigator.pop(c, true)),
      ];
    } else if (state == "cancelled") {
      body = [
        header(
          Symbols.cancel_rounded,
          "Verification cancelled",
          "Nothing changed. You can start again any time.",
        ),
        pill("Close", () => Navigator.pop(c, false), tonal: true),
      ];
    } else if (state == "incoming") {
      body = [
        header(
          Symbols.devices_rounded,
          "Verify this session?",
          "Another of your devices asked to verify. Accept only if you "
              "started it.",
        ),
        pill(
          "Accept",
          busy.value ? null : () => act(VerificationAction.acceptRequest),
        ),
        pill(
          "Decline",
          busy.value
              ? null
              : () async {
                  await act(VerificationAction.cancel);
                  if (c.mounted) Navigator.pop(c, false);
                },
          tonal: true,
        ),
      ];
    } else if (emoji.length == 7) {
      body = [
        header(
          Symbols.compare_arrows_rounded,
          "Compare emoji",
          "Check that the other device shows the same emoji, in the same "
              "order.",
        ),
        Container(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          decoration: BoxDecoration(
            color: cs.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Wrap(
            alignment: WrapAlignment.center,
            runSpacing: 12,
            children: [
              for (final (i, e) in emoji.indexed)
                SizedBox(
                  width: 76,
                  child: Column(
                    children: [
                      Text(e, style: const TextStyle(fontSize: 34)),
                      const SizedBox(height: 4),
                      Text(
                        i < names.length ? names[i] : "",
                        textAlign: TextAlign.center,
                        style: type(12, FontWeight.w500, cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        pill(
          "They match",
          busy.value ? null : () => act(VerificationAction.confirmMatch),
        ),
        pill(
          "They don't match",
          busy.value
              ? null
              : () async {
                  await act(VerificationAction.cancel);
                },
          tonal: true,
        ),
      ];
    } else {
      // Requested, accepted, then the emoji exchange; the compare itself
      // is the last step.
      final (step, label) = switch (state) {
        "ready" => (2, "Starting the emoji compare"),
        "sas" => (3, "Exchanging keys"),
        _ => (1, "Waiting for a device to accept"),
      };
      final waiting = state == "ready" || state == "sas";
      body = [
        header(
          Symbols.devices_rounded,
          waiting ? "Waiting for the other device" : "Check your other devices",
          waiting
              ? "Keep both devices open. The emoji appear here in a moment."
              : "Accept the request on any device where you're signed in. "
                    "The first one to accept is used.",
        ),
        Column(
          spacing: 8,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: step / 4,
                minHeight: 4,
                color: cs.primary,
                backgroundColor: cs.surfaceContainerHighest,
              ),
            ),
            Text(
              "Step $step of 4 · $label",
              style: type(12, FontWeight.w500, cs.onSurfaceVariant),
            ),
          ],
        ),
        pill(
          "Cancel",
          () async {
            await act(VerificationAction.cancel);
            if (c.mounted) Navigator.pop(c, false);
          },
          tonal: true,
        ),
      ];
    }
    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: body,
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<DeviceVerification>("verification", verification))
      ..add(StringProperty("incoming", incoming));
  }
}
