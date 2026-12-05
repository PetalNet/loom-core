import "dart:math" as math;

import "style.dart";

/// One emoji's tapback on a bubble: everyone's count, who reacted first,
/// and your step when one of them is yours.
typedef TapbackEntry = ({
  String key,
  int count,
  String first,
  bool mine,
  Tapback? step,
});

/// The tapbacks on [e], oldest first (the newest draws in front).
List<TapbackEntry> tapbacksOf(Event e) => [
  for (final MapEntry(:key, :value) in e.reactions.entries)
    (
      key: key,
      count: value.length,
      first: value.firstOrNull ?? "",
      mine: e.myReactions.containsKey(key) || e.tapbacks.containsKey(key),
      step:
          e.tapbacks[key] ??
          switch (e.myReactions[key]) {
            null => null,
            "failed" || "failed_permanent" => const Tapback(
              step: "failed",
              retry: false,
            ),
            final s => Tapback(step: s, retry: false),
          },
    ),
];

/// A tapback's colour: yours in your colour, red when it failed for good,
/// anyone else's in the colour of whoever reacted first (Parker 12-04),
/// as their name is drawn, whichever bubble it sits on.
Color tapbackFill(ColorScheme cs, TapbackEntry t) {
  if (!t.mine) return nameHue(t.first);
  // Retriable bridge failures stay at Sent until the explicit Retry.
  final failed = t.step?.step == "failed" && !(t.step?.retry ?? false);
  return failed ? cs.error : cs.primary;
}

/// The stack on one bubble, about 26 dp apart, newest in front at the
/// outer corner. Tapping one toggles yours (adds or removes it).
class Tapbacks extends StatelessWidget {
  const new({
    required this.entries,
    required this.own,
    required this.label,
    required this.onToggle,
    super.key,
  });
  final List<TapbackEntry> entries;

  /// On your message: anchored top-left, mirrored.
  final bool own;
  final String Function(String key) label;
  final ValueChanged<String> onToggle;

  static const box = 35.0;
  static const step = 26.0;

  @override
  Widget build(BuildContext c) {
    final n = entries.length;
    return SizedBox(
      width: box + step * (n - 1),
      height: box + 4,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (final (i, t) in entries.indexed)
            Positioned(
              top: 0,
              // Index n-1 (newest) sits at the outer corner.
              left: own ? step * (n - 1 - i) : null,
              right: own ? null : step * (n - 1 - i),
              child: _One(
                entry: t,
                tailLeft: own,
                label: label(t.key),
                onTap: () => onToggle(t.key),
              ),
            ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<TapbackEntry>("entries", entries))
      ..add(DiagnosticsProperty<bool>("own", own))
      ..add(ObjectFlagProperty<String Function(String)>.has("label", label))
      ..add(ObjectFlagProperty<ValueChanged<String>>.has("onToggle", onToggle));
  }
}

class _One extends StatelessWidget {
  const new({
    required this.entry,
    required this.tailLeft,
    required this.label,
    required this.onTap,
  });
  final TapbackEntry entry;
  final bool tailLeft;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    final s = entry.step?.step;
    final mine = entry.mine;
    final main = tailLeft
        ? const Offset(Tapbacks.box - 14, 14)
        : const Offset(14, 14);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Semantics(
          button: true,
          label:
              "$label ${entry.count}${mine ? ", yours, ${s ?? "sent"}" : ""}",
          child: CustomPaint(
            size: const Size.square(Tapbacks.box),
            painter: _Dots(
              fill: tapbackFill(cs, entry),
              tailLeft: tailLeft,
              // Sending dims the tapback; dots fill as it is delivered/seen.
              dim: mine && s == "sending",
              small: !mine || s == "delivered" || s == "seen",
              mid: !mine || s == "seen",
            ),
            child: SizedBox.square(
              dimension: Tapbacks.box,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned(
                    left: main.dx - 14,
                    top: main.dy - 14,
                    child: SizedBox.square(
                      dimension: 28,
                      child: Center(
                        child: Opacity(
                          opacity: mine && s == "sending" ? .5 : 1,
                          child: Text(
                            label,
                            style: const TextStyle(
                              fontFamily: emojiFamily,
                              fontSize: 15,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (entry.count > 1)
                    Positioned(
                      // The count sits under the circle, away from the tail.
                      left: tailLeft ? null : -2,
                      right: tailLeft ? -2 : null,
                      top: 26,
                      child: Text(
                        "${entry.count}",
                        style: type(
                          10,
                          FontWeight.w600,
                          cs.onSurfaceVariant,
                        ).merge(figures),
                      ),
                    ),
                ],
              ),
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
      ..add(DiagnosticsProperty<TapbackEntry>("entry", entry))
      ..add(DiagnosticsProperty<bool>("tailLeft", tailLeft))
      ..add(StringProperty("label", label))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap));
  }
}

/// OpenBubbles' ReactionClipper proportions, mirrored away from the bubble.
/// The tail dots are hollow until [small] / [mid] fill them.
class _Dots extends CustomPainter {
  const new({
    required this.fill,
    required this.tailLeft,
    required this.dim,
    required this.small,
    required this.mid,
  });
  final Color fill;
  final bool tailLeft;
  final bool dim;
  final bool small;
  final bool mid;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    Offset at(double x, double y) => Offset(tailLeft ? w - x : x, y);
    final circles = [
      (at(w * .4, w * .4), w * .4, true),
      (at(w * .7, w * .7), w * .15, mid),
      (at(w * .9125, w * .9125), w * .0875, small),
    ];
    final color = dim ? fill.withValues(alpha: fill.a * .5) : fill;
    for (final (o, r, solid) in circles) {
      if (solid) {
        canvas.drawCircle(o, r, Paint()..color = color);
      } else {
        canvas.drawCircle(
          o,
          math.max(r - .75, .5),
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Dots old) =>
      old.fill != fill ||
      old.tailLeft != tailLeft ||
      old.dim != dim ||
      old.small != small ||
      old.mid != mid;
}

/// Under a bubble with one of your tapbacks failed: the composer-error red
/// line. Retriable bridge failures offer an explicit Retry instead.
class TapbackRetry extends StatelessWidget {
  const new({required this.bad, required this.onRetry, super.key});
  final TapbackEntry bad;
  final ValueChanged<String> onRetry;

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    final retry = bad.step?.retry ?? false;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onRetry(bad.key),
        child: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 4,
            children: [
              Icon(
                retry ? Symbols.refresh_rounded : Symbols.error_rounded,
                size: 14,
                color: cs.error,
                fill: 1,
              ),
              Text(
                retry ? "Retry" : "Tap to retry",
                style: type(12, FontWeight.w500, cs.error),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<TapbackEntry>("bad", bad))
      ..add(ObjectFlagProperty<ValueChanged<String>>.has("onRetry", onRetry));
  }
}
