import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

/// Clamps the rendered lines, including soft wraps, at the bubble's width.
class ExpandableBody extends StatefulWidget {
  const new(this.span, {this.actionColor, super.key});
  final TextSpan span;
  final Color? actionColor;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<TextSpan>("span", span))
      ..add(ColorProperty("actionColor", actionColor));
  }

  @override
  State<ExpandableBody> createState() => _ExpandableBodyState();
}

class _ExpandableBodyState extends State<ExpandableBody> {
  static const _limit = 15;
  static const _allowedExtraLines = 2;
  bool _expanded = false;

  void toggle() {
    final scrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
    final body = context.findRenderObject()! as RenderBox;
    final top = body.localToGlobal(Offset.zero).dy;
    // When the first line has scrolled out of view, keep the tapped
    // collapse control in place instead of restoring an offscreen line.
    final viewport = scrollable?.context.findRenderObject();
    final anchorBottom =
        _expanded &&
        viewport is RenderBox &&
        top < viewport.localToGlobal(Offset.zero).dy;
    double anchor(RenderBox box) => box
        .localToGlobal(
          anchorBottom ? box.size.bottomLeft(Offset.zero) : Offset.zero,
        )
        .dy;
    final before = anchor(body);
    setState(() => _expanded = !_expanded);
    if (scrollable == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !scrollable.mounted) return;
      final after = anchor(context.findRenderObject()! as RenderBox);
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
        maxLines: _limit + _allowedExtraLines,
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
            style: TextButton.styleFrom(
              foregroundColor: widget.actionColor,
              textStyle: DefaultTextStyle.of(c).style.merge(widget.span.style),
              padding: EdgeInsets.zero,
              minimumSize: Size.zero,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(_expanded ? "Show less" : "Show more", maxLines: 1),
          ),
        ],
      );
    },
  );
}
