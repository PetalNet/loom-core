import "package:flutter/foundation.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";

import "../app/theme.dart";

/// Loading (stock1, 1): the Loom knot instead of a spinner, breathing; a bar
/// and a label only when there is a real count to show.
class KnotLoader extends HookWidget {
  const new({this.done, this.total, this.label, super.key});
  final int? done;
  final int? total;
  final String? label;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final still = MediaQuery.disableAnimationsOf(c);
    final pulse = useAnimationController(
      duration: const Duration(milliseconds: 1400),
    );
    useEffect(() {
      if (!still) pulse.repeat(reverse: true);
      return null;
    }, [still]);
    final counted = done != null && total != null && total! > 0;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: Tween<double>(begin: .55, end: 1).animate(pulse),
            child: SvgPicture.asset(
              "assets/loom-logo.svg",
              width: 72,
              height: 72,
              semanticsLabel: "Loading",
            ),
          ),
          if (counted) ...[
            const SizedBox(height: 28),
            SizedBox(
              width: 140,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: done! / total!,
                  minHeight: 4,
                  color: s.primary,
                  backgroundColor: s.surfaceContainerHigh,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              label ?? "Syncing $done of $total chats",
              style: type(13, FontWeight.w400, s.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IntProperty("done", done))
      ..add(IntProperty("total", total))
      ..add(StringProperty("label", label));
  }
}
