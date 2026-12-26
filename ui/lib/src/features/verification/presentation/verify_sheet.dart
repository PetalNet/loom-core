import "dart:async";

import "package:flutter/foundation.dart"
    show
        DiagnosticPropertiesBuilder,
        DiagnosticsProperty,
        ObjectFlagProperty,
        StringProperty;
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "../../../app/theme.dart";
import "../../../components/loom_dialog.dart";
import "../../../shared/debug.dart";
import "../../../shared/shown_id.dart";
import "../../session/application/account.dart";
import "../../session/domain/session.dart";

/// The round icon, title and one line every verification and recovery step
/// opens with. [userId] is the person the step is about: their whole Matrix
/// ID, under the title that names them.
Widget verifyHeader(
  ColorScheme cs,
  IconData icon,
  String title,
  String line, {
  Color? tint,
  String? userId,
}) => Column(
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
    if (userId != null) ...[
      const SizedBox(height: 4),
      Text(
        userId,
        textAlign: TextAlign.center,
        style: type(13, FontWeight.w500, cs.onSurfaceVariant),
      ),
    ],
    const SizedBox(height: 6),
    Text(
      line,
      textAlign: TextAlign.center,
      style: type(14, FontWeight.w400, cs.onSurfaceVariant),
    ),
  ],
);

/// A full-width action of those steps.
Widget verifyPill(
  String label,
  VoidCallback? onPressed, {
  bool tonal = false,
}) => SizedBox(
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

/// Someone else to verify: their Matrix user ID and the name to show.
typedef VerifyPerson = ({String userId, String name});

extension VerificationSheet on BuildContext {
  /// Verifies this device with another of the account's devices, or
  /// [person] in the direct chat with them, in a dialog: waiting, the seven
  /// emoji to compare, then done. The flow is a request this device sent or
  /// one it received ([incoming], with the state [first] read for it).
  /// Returns true when the device or the person ended up verified.
  Future<bool> showVerification(
    DeviceVerification verification, {
    String? incoming,
    VerificationSnapshot? first,
    VerifyPerson? person,
  }) async =>
      await showLoomDialog<bool>(
        context: this,
        barrierDismissible: false,
        useRootNavigator: true,
        builder: (_) => _VerifySheet(
          verification: verification,
          incoming: incoming,
          first: first,
          person: person,
        ),
      ) ??
      false;
}

/// What the [IncomingVerification]s of one session share. A room's route has
/// another home page under it, so there can be more than one.
class _Asking {
  new _();
  factory of(LoomSession session) => _of[session] ??= _Asking._();
  static final _of = Expando<_Asking>();

  /// Who shows a request now, if anyone does.
  Object? by;

  /// How many were shown. An answer asked for before the last one is about a
  /// request that has been seen.
  int shown = 0;

  /// What each does once this device is verified.
  final onVerified = <Future<void> Function()>{};
}

/// Asks the user about requests from their other devices, and from other
/// people, while Loom is open; accepting opens the same dialog.
class IncomingVerification extends HookConsumerWidget {
  const new({required this.onVerified, required this.child, super.key});
  final Future<void> Function() onVerified;
  final Widget child;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final LoomSession s = ref.watch(currentSessionProvider);
    // The newest callback, without restarting the timer when it changes.
    final ObjectRef<Future<void> Function()> verified = useRef(onVerified)
      ..value = onVerified;
    useEffect(() {
      final DeviceVerification? v = s.verification;
      if (v == null) return null;
      final asking = _Asking.of(s);
      final me = Object();
      Future<void> tell() => verified.value();
      asking.onVerified.add(tell);
      final t = Timer.periodic(const Duration(seconds: 2), (_) async {
        if (asking.by != null || !c.mounted) return;
        final int shown = asking.shown;
        final String? flow;
        final VerificationSnapshot? first;
        try {
          flow = await v.incomingVerification();
          // Who is asking, so the dialog opens on the right words.
          first = flow == null ? null : await v.verificationState(flowId: flow);
        } on Object {
          return;
        }
        if (flow == null ||
            first == null ||
            !c.mounted ||
            asking.by != null ||
            asking.shown != shown) {
          return;
        }
        asking
          ..by = me
          ..shown += 1;
        try {
          final bool done = await c.showVerification(
            v,
            incoming: flow,
            first: first,
          );
          // Verifying someone else says nothing about this device.
          if (done && first.peer == null) {
            for (final Future<void> Function() tell in [...asking.onVerified]) {
              await tell();
            }
          }
        } finally {
          if (asking.by == me) {
            asking
              ..by = null
              ..shown += 1;
          }
        }
      });
      return () {
        t.cancel();
        asking.onVerified.remove(tell);
        // Its dialog goes with the page it is over; the others go on asking.
        if (asking.by == me) asking.by = null;
      };
      // verified is a ref, the same object every build.
      // ignore_keys: verified
    }, [s]);
    return child;
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(
      ObjectFlagProperty<Future<void> Function()>.has("onVerified", onVerified),
    );
  }
}

class _VerifySheet extends HookWidget {
  const new({
    required this.verification,
    this.incoming,
    this.first,
    this.person,
  });
  final DeviceVerification verification;
  final String? incoming;
  final VerificationSnapshot? first;
  final VerifyPerson? person;

  @override
  Widget build(BuildContext c) {
    final DeviceVerification v = verification;
    final ValueNotifier<String?> flow = useState<String?>(incoming);
    final ValueNotifier<VerificationSnapshot?> snap =
        useState<VerificationSnapshot?>(first);
    final ValueNotifier<String?> error = useState<String?>(null);
    final ValueNotifier<bool> busy = useState(false);
    // Only steps that need no judgement advance by themselves; the match
    // is always the person's call.
    final ObjectRef<bool> started = useRef(false);

    Future<void> act(VerificationAction a) async {
      if (flow.value case final f?) {
        busy.value = true;
        try {
          await v.verificationAction(flowId: f, action: a);
        } on Object catch (e) {
          trace("verification: $e");
          if (c.mounted) error.value = "Verification stopped. Try again.";
        } finally {
          if (c.mounted) busy.value = false;
        }
      }
    }

    useEffect(() {
      var live = true;
      // A slow request can span several timer ticks. Keep one poll in
      // flight so a later response cannot replace the active flow.
      var polling = false;
      Future<void> tick() async {
        if (polling) return;
        polling = true;
        try {
          final String id =
              flow.value ??
              await switch (person) {
                final VerifyPerson p? => v.requestUserVerification(
                  userId: p.userId,
                ),
                null => v.requestSelfVerification(),
              };
          if (!live) return;
          flow.value = id;
          final VerificationSnapshot next = await v.verificationState(
            flowId: id,
          );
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
            final bool unset = e.toString().contains("no cross-signing");
            error.value = switch (person) {
              final VerifyPerson p? when unset =>
                "${p.name} hasn't set up encryption, so there is nothing "
                    "to compare yet.",
              final VerifyPerson p? =>
                "Couldn't ask ${p.name}. Check your connection.",
              null when unset =>
                "Set up recovery first, in Settings › Security.",
              null => "Couldn't reach your other devices.",
            };
          }
        } finally {
          polling = false;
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
      // One polling loop for the dialog's life: it reads flow, snap and error
      // through their notifiers on each tick, and v never changes.
      // ignore_keys: act, error.value, flow.value, person, snap.value, v
    }, const []);

    // The other person, when this is not between the account's own devices.
    final String? who =
        person?.name ??
        snap.value?.peerName ??
        switch (snap.value?.peer) {
          final String id => shownId(id),
          null => null,
        };
    // A name is anyone's to take, so every step about them also shows who
    // they are: the whole Matrix ID, unless that is already the name.
    final String? whoId = switch (person?.userId ?? snap.value?.peer) {
      final String id? when shownId(id) != who => shownId(id),
      _ => null,
    };

    final ColorScheme cs = Theme.of(c).colorScheme;
    final String? state = snap.value?.state;
    final List<String> emoji = snap.value?.emoji ?? const [];
    final List<String> names = snap.value?.emojiNames ?? const [];

    Widget header(IconData icon, String title, String line, {Color? tint}) =>
        verifyHeader(cs, icon, title, line, tint: tint, userId: whoId);
    const Widget Function(String label, VoidCallback? onPressed, {bool tonal})
    pill = verifyPill;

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
          who == null ? "Device verified" : "$who is verified",
          who == null
              ? "This session can now read your encrypted chats."
              : "You compared emoji, so you know these messages are "
                    "really theirs.",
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
          who == null ? Symbols.devices_rounded : Symbols.person_check_rounded,
          who == null ? "Verify this session?" : "Verify $who?",
          who == null
              ? "Another of your devices asked to verify. Accept only if you "
                    "started it."
              : "$who asked to compare emoji with you. Do it in person or "
                    "on a call, so you know it's them.",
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
          who == null
              ? "Check that the other device shows the same emoji, in the "
                    "same order."
              : "Check that $who sees the same emoji, in the same order.",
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
      // is the last step, and is done only once its result is in.
      final confirming = state == "confirming";
      final (int step, String label) = switch (state) {
        "ready" => (2, "Starting the emoji compare"),
        "sas" => (3, "Exchanging keys"),
        "confirming" => (4, "Checking the result"),
        _ when who != null => (1, "Waiting for $who to accept"),
        _ => (1, "Waiting for a device to accept"),
      };
      final bool waiting = state == "ready" || state == "sas";
      body = [
        if (confirming)
          header(
            who == null
                ? Symbols.devices_rounded
                : Symbols.person_check_rounded,
            "Finishing up",
            "Keep this open while Loom checks that the compare took.",
          )
        else if (who == null)
          header(
            Symbols.devices_rounded,
            waiting
                ? "Waiting for the other device"
                : "Check your other devices",
            waiting
                ? "Keep both devices open. The emoji appear here in a moment."
                : "Accept the request on any device where you're signed in. "
                      "The first one to accept is used.",
          )
        else
          header(
            Symbols.person_check_rounded,
            "Waiting for $who",
            waiting
                ? "Keep this open. The emoji appear here in a moment."
                : "Loom sent $who a request to verify. Ask them to "
                      "accept it in their app.",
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
        pill("Cancel", () async {
          await act(VerificationAction.cancel);
          if (c.mounted) Navigator.pop(c, false);
        }, tonal: true),
      ];
    }
    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: SingleChildScrollView(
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
      ..add(
        DiagnosticsProperty<DeviceVerification>("verification", verification),
      )
      ..add(StringProperty("incoming", incoming))
      ..add(DiagnosticsProperty<VerificationSnapshot?>("first", first))
      ..add(DiagnosticsProperty<VerifyPerson?>("person", person));
  }
}
