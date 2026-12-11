import "dart:math" as math;

import "package:material_ui/material_ui.dart";

/// Adapted from the OpenBubbles iOS reply-line painter (Apache-2.0;
/// see third_party/openbubbles). Each half is local to its painted box.
Widget replyArcs(
  BuildContext context, {
  required bool own,
  required Widget child,
  bool upper = false,
  bool lower = false,
  double leftInset = 0,
  Alignment? alignment,
}) => !upper && !lower
    ? child
    : CustomPaint(
        painter: _ReplyArcs(
          own: own,
          upper: upper,
          lower: lower,
          leftInset: leftInset,
          bubbleLimit: MediaQuery.sizeOf(context).width * .75,
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
        ),
        child: SizedBox(
          width: double.infinity,
          child: alignment == null
              ? child
              : Align(alignment: alignment, child: child),
        ),
      );

class _ReplyArcs extends CustomPainter {
  const new({
    required this.own,
    required this.upper,
    required this.lower,
    required this.leftInset,
    required this.bubbleLimit,
    required this.color,
  });

  final bool own;
  final bool upper;
  final bool lower;
  final double leftInset;
  final double bubbleLimit;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    final radius = math.min<double>(mid, 30);
    final lane = own ? leftInset + 35 : size.width - 35;
    final turn = own ? lane + radius : lane - radius;
    final end = own
        ? math.max(turn, size.width + 5 - bubbleLimit)
        : math.min(turn, leftInset + bubbleLimit);
    final path = Path();
    if (upper) {
      path
        ..moveTo(lane, 0)
        ..lineTo(lane, mid - radius)
        ..arcToPoint(
          Offset(turn, mid),
          clockwise: !own,
          radius: Radius.circular(radius),
        )
        ..lineTo(end, mid);
    }
    if (lower) {
      path
        ..moveTo(lane, size.height)
        ..lineTo(lane, mid + radius)
        ..arcToPoint(
          Offset(turn, mid),
          clockwise: own,
          radius: Radius.circular(radius),
        )
        ..lineTo(own ? end : math.max(0, end), mid);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_ReplyArcs oldDelegate) =>
      (own, upper, lower, leftInset, bubbleLimit, color) !=
      (
        oldDelegate.own,
        oldDelegate.upper,
        oldDelegate.lower,
        oldDelegate.leftInset,
        oldDelegate.bubbleLimit,
        oldDelegate.color,
      );
}
