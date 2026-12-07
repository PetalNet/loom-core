import "dart:math" as math;

import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";

import "debug.dart";
import "knot/formation.dart";
import "style.dart";

/// The splash: Parker's logo formation from his motion lab (`knot/`, the
/// locked knot animation): open strands wave, join and feed into the knot,
/// then colour circulates until Loom is ready, over a faint glow with the
/// name and a pulsing status line.
///
/// On web, `web/index.html` carries the first splash on its own: it plays the
/// same formation as video from the first paint, above Flutter, and shows
/// this splash's status. It fades only once the app's first real screen is
/// up ([watchPageSplash]), so there is no hand-off between two renderers.
/// Until then this splash draws only the ground.
class Splash extends HookWidget {
  const new({this.status = "Starting…", super.key});
  final String status;

  /// Status pulse, in ms. `web/index.html` uses the same period.
  static const pulseMs = 2000;

  /// Any long period; the clock only schedules frames.
  static const _cycleMs = 42000;

  static const _ground = Color(0xff0a0a0a);

  /// Epoch ms the formation began. Read once, on the first splash, so the
  /// splashes main.dart shows in turn continue one timeline.
  static final double _formationStart = formationEpochStart();

  /// Splashes on screen now. A splash in a page below the current one (a
  /// deep link stacks the inbox under the room) does not count: Riverpod
  /// pauses its watches, so it would never leave and the page splash would
  /// never fade.
  static var _shown = 0;

  /// [_shown], for tests.
  @visibleForTesting
  static int get onScreen => _shown;

  /// Whether [watchPageSplash] is counting frames toward the page's fade.
  static var _watching = false;

  /// On web, fades `web/index.html`'s splash once no [Splash] is left on
  /// screen and Flutter has drawn eight frames in a row about one vsync
  /// apart. Right after a new screen builds, Flutter is still catching up
  /// and shows frames late, so fading at once would flash a half-drawn
  /// frame. Call once after `runApp`; each splash that goes calls it again.
  static void watchPageSplash() {
    if (_watching || !pageSplashUp()) return;
    _watching = true;
    Duration? last;
    var steady = 0;
    var frames = 0;
    void frame(Duration at) {
      if (_shown > 0) {
        _watching = false;
        return;
      }
      final gap = last == null ? null : at - last!;
      last = at;
      steady = gap != null && gap < const Duration(milliseconds: 34)
          ? steady + 1
          : 0;
      // A device too slow for eight steady frames still gets the app after
      // about two seconds of frames.
      if (steady >= 8 || ++frames >= 120) return pageSplashDone();
      WidgetsBinding.instance
        ..addPostFrameCallback(frame)
        ..scheduleFrame();
    }

    WidgetsBinding.instance
      ..addPostFrameCallback(frame)
      ..scheduleFrame();
  }

  @override
  Widget build(BuildContext context) {
    final page = useMemoized(pageSplashUp);
    final visible = TickerMode.valuesOf(context).enabled;
    useEffect(() {
      if (!visible) return null;
      _shown++;
      return () {
        _shown--;
        watchPageSplash();
      };
    }, [visible]);
    useEffect(() {
      if (page) pageSplashStatus(status);
      return null;
    }, [status]);
    final still = MediaQuery.disableAnimationsOf(context);
    final clock = useAnimationController(
      duration: const Duration(milliseconds: _cycleMs),
    );
    useEffect(() {
      if (!still && !page) clock.repeat();
      return null;
    }, [still]);
    if (page) return const ColoredBox(color: _ground);
    // The clock only schedules frames; each phase comes from the wall clock
    // on every frame, as the CSS in web/index.html computes it.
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
