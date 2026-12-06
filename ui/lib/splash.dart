import "dart:math" as math;

import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";

import "debug.dart";
import "knot/formation.dart";
import "style.dart";

/// The splash: Parker's logo formation from his motion lab (`knot/`, the
/// locked knot animation): open strands wave, join and feed into the knot,
/// then colour circulates until Loom is ready, over a faint glow with the
/// name and a pulsing status line. `web/index.html` plays the same formation
/// as video before Flutter starts and hands over its timeline
/// ([formationEpochStart]), so this splash continues mid-animation instead of
/// restarting.
class Splash extends HookWidget {
  const new({this.status = "Starting…", super.key});
  final String status;

  /// Status pulse, in ms. `web/index.html` uses the same period.
  static const pulseMs = 2000;

  /// Any long period; the clock only schedules frames.
  static const _cycleMs = 42000;

  static const _ground = Color(0xff0a0a0a);

  /// The page's video gives way after this many frames in a row arrive
  /// within [_steadyGap] of the last, or after [_liveBy] regardless.
  static const _steadyFrames = 8;
  static const _steadyGap = Duration(milliseconds: 34);
  static const _liveBy = Duration(seconds: 2);

  /// Epoch ms the formation began. Read once, on the first splash, so the
  /// splashes main.dart shows in turn continue one timeline.
  static final double _formationStart = formationEpochStart();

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
    useEffect(() {
      // The page's video gives way once frames come steadily: right after
      // the first, Flutter is still catching up and shows them late (see
      // formationLive).
      Duration? first;
      Duration? last;
      var steady = 0;
      void count(Duration at) {
        final gap = last == null ? null : at - last!;
        first ??= at;
        last = at;
        steady = gap != null && gap < _steadyGap ? steady + 1 : 0;
        if (steady >= _steadyFrames || at - first! > _liveBy) {
          return formationLive();
        }
        WidgetsBinding.instance
          ..addPostFrameCallback(count)
          ..scheduleFrame();
      }

      WidgetsBinding.instance.addPostFrameCallback(count);
      return null;
    }, const []);
    // The clock only schedules frames; each phase comes from the wall clock
    // on every frame, as the CSS in web/index.html computes it, so the
    // hand-off cannot jump.
    double phase(int period) =>
        still ? 0 : DateTime.now().millisecondsSinceEpoch % period / period;
    double seconds() => math.max(
      0,
      (DateTime.now().microsecondsSinceEpoch / 1000 - _formationStart) / 1000,
    );
    // Material gives the text the theme's font and no debug underline.
    return Material(
      color: _ground,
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
              builder: (_, _) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.fromSize(
                    size: formationSize,
                    child: ClipRect(
                      child: RepaintBoundary(
                        child: CustomPaint(
                          painter: still
                              ? formedKnot(_ground)
                              : formationAt(seconds(), _ground),
                        ),
                      ),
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
              ),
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
