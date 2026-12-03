import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

/// Clamps the rendered lines, including soft wraps, at the bubble's width.
class ExpandableBody extends StatefulWidget {
  const new(this.span, {super.key});
  final TextSpan span;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<TextSpan>("span", span));
  }

  @override
  State<ExpandableBody> createState() => _ExpandableBodyState();
}

class _ExpandableBodyState extends State<ExpandableBody> {
  static const _limit = 15;
  bool _expanded = false;

  void toggle() {
    final scrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
    final before = (context.findRenderObject()! as RenderBox)
        .localToGlobal(Offset.zero)
        .dy;
    setState(() => _expanded = !_expanded);
    if (scrollable == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollable.mounted) return;
      final after = (context.findRenderObject()! as RenderBox)
          .localToGlobal(Offset.zero)
          .dy;
      final p = scrollable.position;
      // The reversed chat lays out from the bottom. Keep the first line at
      // its original screen position as the rest unfolds below it.
      final delta = p.axisDirection == AxisDirection.up
          ? before - after
          : after - before;
      if (delta.abs() > .5) {
        p.jumpTo(
          (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent),
        );
      }
    });
  }

  @override
  Widget build(BuildContext c) => LayoutBuilder(
    builder: (c, constraints) {
      final measure = TextPainter(
        text: TextSpan(
          style: DefaultTextStyle.of(c).style,
          children: [widget.span],
        ),
        textDirection: Directionality.of(c),
        textScaler: MediaQuery.textScalerOf(c),
        locale: Localizations.maybeLocaleOf(c),
        maxLines: _limit,
      )..layout(maxWidth: constraints.maxWidth);
      final clipped = measure.didExceedMaxLines;
      measure.dispose();
      final text = Text.rich(
        widget.span,
        maxLines: clipped && !_expanded ? _limit : null,
      );
      if (!clipped) return text;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          text,
          TextButton(
            onPressed: toggle,
            child: Text(_expanded ? "Show less" : "Show more"),
          ),
        ],
      );
    },
  );
}
