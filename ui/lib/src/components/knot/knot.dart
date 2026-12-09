import "dart:async";
import "package:flutter/foundation.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";

import "../../shared/debug.dart";

/// The Loom knot mark (`assets/loom-logo.svg`). Drawn from the picture
/// [precacheKnot] decoded before the first frame, so it is there from the
/// first paint instead of popping in once the asset loads.
class Knot extends StatelessWidget {
  const new({required this.size, super.key});
  final double size;

  static PictureInfo? _picture;

  @override
  Widget build(BuildContext context) => _picture == null
      ? SvgPicture.asset("assets/loom-logo.svg", width: size, height: size)
      : CustomPaint(size: Size.square(size), painter: _Picture(_picture!));

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DoubleProperty("size", size));
  }
}

/// Decodes the knot once; call before `runApp`.
Future<void> precacheKnot() async {
  try {
    Knot._picture ??= await vg.loadPicture(
      const SvgAssetLoader("assets/loom-logo.svg"),
      null,
    );
  } on Object catch (e) {
    trace("knot precache failed: $e");
  }
}

class _Picture extends CustomPainter {
  const new(this.info);
  final PictureInfo info;
  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / info.size.width, size.height / info.size.height)
      ..drawPicture(info.picture)
      ..restore();
  }

  @override
  bool shouldRepaint(_Picture oldDelegate) => oldDelegate.info != info;
}
