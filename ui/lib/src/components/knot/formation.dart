import "package:flutter/widgets.dart";

import "network_palette.dart";
import "weave_motion.dart";
import "weave_painter.dart";

export "formation_clock_stub.dart"
    if (dart.library.js_interop) "formation_clock_web.dart";

// Parker's logo formation on the timeline of his logo film (motion_lab
// docs/LOGO_FILM.md, tool/render_logo_film.dart), up to the formed logo:
// 0–2.6 s the open strands wave, 2.6–7.4 s their ends join and feed into the
// knot, then colour circulates around it for as long as Loom loads. The film's
// settle, hold and tension/fall are not part of the splash.

/// When the ends start to join, in seconds.
const double formationStart = 2.6;

/// When the knot is formed and colour starts to circulate, in seconds.
const double formationEnd = formationStart + 4.8;

/// The logical size the splash paints the formation at.
/// `tool/render_formation_frames.dart` renders the same size, so the web
/// page's video matches the Flutter splash it hands off to.
const Size formationSize = Size(320, 180);

final ThreadLoading _loop = ThreadLoading(1 / 6.4);

/// The formation [seconds] into its timeline, at the app's detail.
WeavePainter formationAt(double seconds, Color ground) => WeavePainter(
  ((seconds - formationStart) / 4.8).clamp(0, 1),
  ground,
  colors: loomThreadPalette,
  circulation: seconds <= formationEnd ? 0 : _loop.x(seconds - formationEnd),
  breeze: seconds / 8,
  breezeStrength: 1,
);

/// The completed knot at rest, for reduced motion.
WeavePainter formedKnot(Color ground) =>
    WeavePainter(1, ground, colors: loomThreadPalette);
