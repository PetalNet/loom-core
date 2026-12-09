import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

/// Blends scrolling content into the scaffold without intercepting input.
///
/// The blend eases in and out rather than ramping linearly, so
/// the content has no visible edge where the fade starts or ends (Eli 12-05:
/// a linear fade "ramps slowly and then cuts off hard").
class ScrollEdgeFade extends StatelessWidget {
  const new({
    required this.extent,
    this.clearance = 0,
    this.bottom = false,
    this.overhang = 0,
    super.key,
  });
  final double extent;
  // A nonzero clearance puts the fade at the bottom with a solid band for
  // floating controls. The extent includes that band.
  final double clearance;

  /// A bottom fade without a solid band.
  final bool bottom;

  /// How far the fade reaches past the stack's bottom edge, under controls
  /// painted after the stack.
  final double overhang;

  static const _steps = 8;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DoubleProperty("extent", extent))
      ..add(DoubleProperty("clearance", clearance))
      ..add(DiagnosticsProperty<bool>("bottom", bottom))
      ..add(DoubleProperty("overhang", overhang));
  }

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).scaffoldBackgroundColor;
    final bottom = this.bottom || clearance > 0 || overhang > 0;
    final solid = extent <= 0 ? 0.0 : clearance / extent;
    return Positioned(
      top: bottom ? null : 0,
      bottom: bottom ? -overhang : null,
      left: 0,
      right: 0,
      height: extent,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: bottom ? Alignment.bottomCenter : Alignment.topCenter,
              end: bottom ? Alignment.topCenter : Alignment.bottomCenter,
              colors: [
                for (var i = 0; i <= _steps; i++)
                  surface.withValues(
                    alpha: 1 - Curves.easeInOut.transform(i / _steps),
                  ),
              ],
              stops: [
                for (var i = 0; i <= _steps; i++)
                  solid + (1 - solid) * i / _steps,
              ],
            ),
          ),
        ),
      ),
    );
  }
}
