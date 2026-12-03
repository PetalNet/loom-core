import "dart:math" as math;

import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";

import "debug.dart";
import "style.dart";

/// Splash D, "Ring Spinner", from Parker's July mockups
/// (loom-ui `_reference/loom-mocks/curated/mockups/loading-screens.html`):
/// the breathing Loom knot inside a spinning ring over a faint radial glow,
/// the name, and a pulsing status line. `web/index.html` draws the same
/// screen before Flutter starts; both take their animation phase from the
/// wall clock, so the hand-off neither jumps nor restarts.
class Splash extends HookWidget {
  const new({this.status = "Starting…", super.key});
  final String status;

  /// Ring turn, knot breath and status pulse, in ms. `web/index.html` uses
  /// the same periods.
  static const spinMs = 1200;
  static const breathMs = 2800;
  static const pulseMs = 2000;

  /// Any long period; the clock only schedules frames.
  static const _cycleMs = 42000;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final clock = useAnimationController(
      duration: const Duration(milliseconds: _cycleMs),
    );
    useEffect(() {
      if (!still) clock.repeat();
      return null;
    }, [still]);
    // The clock only schedules frames; each phase comes from the wall clock
    // on every frame, as the CSS in web/index.html computes it, so the
    // hand-off cannot jump.
    double phase(int period) =>
        still ? 0 : DateTime.now().millisecondsSinceEpoch % period / period;
    // Material gives the text the theme's font and no debug underline.
    return Material(
      color: const Color(0xff0a0a0a),
      child: Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            const DecoratedBox(
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [Color(0x142d6cf6), Color(0x002d6cf6)],
                  stops: [0, .7],
                ),
              ),
              child: SizedBox.square(dimension: 300),
            ),
            AnimatedBuilder(
              animation: clock,
              builder: (_, _) {
                final b = phase(breathMs);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox.square(
                      dimension: 96,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          const DecoratedBox(
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              border: Border.fromBorderSide(
                                BorderSide(color: Color(0xff1a1a1a), width: 2),
                              ),
                            ),
                            child: SizedBox.expand(),
                          ),
                          Transform.rotate(
                            angle: phase(spinMs) * 2 * math.pi,
                            child: const CustomPaint(
                              painter: _Arc(),
                              size: Size.square(98),
                            ),
                          ),
                          // Linear .55 → 1 → .55, like KnotLoader and the
                          // CSS `breathe` keyframes.
                          Opacity(
                            opacity: still
                                ? 1
                                : .55 + .45 * (1 - (2 * b - 1).abs()),
                            child: const Knot(size: 72),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      "Loom",
                      style: type(24, FontWeight.w700, Colors.white).copyWith(
                        letterSpacing: -.5,
                        height: 30 / 24,
                        leadingDistribution: TextLeadingDistribution.even,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Opacity(
                      opacity: still
                          ? 1
                          : .4 + .6 * math.sin(phase(pulseMs) * math.pi),
                      child: Text(
                        status,
                        style:
                            type(
                              13,
                              FontWeight.w400,
                              const Color(0xff6b6b6b),
                            ).copyWith(
                              height: 16 / 13,
                              leadingDistribution: TextLeadingDistribution.even,
                            ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("status", status));
  }
}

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

/// The top quarter of a 2 px ring, like CSS `border-top-color`.
class _Arc extends CustomPainter {
  const new();
  @override
  void paint(Canvas canvas, Size size) => canvas.drawArc(
    Offset.zero & size,
    -math.pi * 3 / 4,
    math.pi / 2,
    false,
    Paint()
      ..color = blue
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2,
  );

  @override
  bool shouldRepaint(_Arc oldDelegate) => false;
}
