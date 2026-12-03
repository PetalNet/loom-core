import "dart:math" as math;

import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";

import "style.dart";

/// Splash D, "Ring Spinner", from Parker's July mockups
/// (loom-ui `_reference/loom-mocks/curated/mockups/loading-screens.html`):
/// the logo inside a spinning ring over a faint radial glow, the name, and a
/// pulsing status line. `web/index.html` draws the same screen before Flutter
/// starts.
class Splash extends HookWidget {
  const new({this.status = "Starting…", super.key});
  final String status;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final spin = useAnimationController(
      duration: const Duration(milliseconds: 1200),
    );
    final pulse = useAnimationController(duration: const Duration(seconds: 2));
    useEffect(() {
      if (!still) {
        spin.repeat();
        pulse.repeat();
      }
      return null;
    }, [still]);
    return ColoredBox(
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
            Column(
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
                      RotationTransition(
                        turns: spin,
                        child: const CustomPaint(
                          painter: _Arc(),
                          size: Size.square(98),
                        ),
                      ),
                      SvgPicture.asset(
                        "assets/loom-logo.svg",
                        width: 72,
                        height: 72,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  "Loom",
                  style: type(24, FontWeight.w700, Colors.white).copyWith(
                    letterSpacing: -.5,
                  ),
                ),
                const SizedBox(height: 8),
                AnimatedBuilder(
                  animation: pulse,
                  builder: (_, child) => Opacity(
                    opacity: still
                        ? 1
                        : .4 + .6 * math.sin(pulse.value * math.pi),
                    child: child,
                  ),
                  child: Text(
                    status,
                    style: type(13, FontWeight.w400, const Color(0xff6b6b6b)),
                  ),
                ),
              ],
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
