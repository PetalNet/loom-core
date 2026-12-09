// Ported from Parker's Loom motion lab (NAS: /mnt/nas/Tooling/janet-202/loom/mac-Developer-Loom/Loom/examples/motion_lab/lib/knot_model.dart),
// with his approval, for the splash's formation. KnotFailureTiming
// (tension/fall only) is not ported.
// Parker's code is kept as written; these lints would restyle it.
// ignore_for_file: avoid_classes_with_only_static_members, avoid_multiple_declarations_per_line, parameter_assignments, specify_nonobvious_property_types

import "dart:math" as math;
import "dart:ui";

import "weave_geometry.dart";

class KnotPoint {
  const new(this.x, this.y, this.z);
  final double x, y, z;
  KnotPoint operator +(KnotPoint b) => KnotPoint(x + b.x, y + b.y, z + b.z);
  KnotPoint operator -(KnotPoint b) => KnotPoint(x - b.x, y - b.y, z - b.z);
  KnotPoint operator *(double s) => KnotPoint(x * s, y * s, z * s);
  double dot(KnotPoint b) => x * b.x + y * b.y + z * b.z;
  double get length => math.sqrt(dot(this));
  Offset get xy => Offset(x, y);
  static KnotPoint mix(KnotPoint a, KnotPoint b, double t) => a + (b - a) * t;
}

/// A closed space curve lifted from Loom's own signed crossing diagram.
/// The XY projection follows the logo; opposing crossings have distinct Z.
/// This preserves the logo's topology instead of substituting a generic torus.
class LoomKnot {
  // Shared by the visible tube and the offline self-contact constraints.
  static const tubeRadius = .0275;
  static final order = loomCrossings.expand((p) => [p.$1, p.$2]).toList()
    ..sort();
  static final int bottom = () {
    var result = 0;
    for (var i = 1; i < loomThread.length - 1; i++) {
      if (loomThread[i].dy > loomThread[result].dy) result = i;
    }
    return result;
  }();
  static double get origin => bottom / (loomThread.length - 1);
  static final int direction =
      (loomThread[(bottom + 1) % (loomThread.length - 1)].dx -
              loomThread[(bottom - 1) % (loomThread.length - 1)].dx) >
          0
      ? -1
      : 1;

  static double depth(double q) {
    q %= 1;
    var i = order.lastIndexWhere((value) => value <= q);
    if (i < 0) i = order.length - 1;
    final a = order[i];
    final b = order[(i + 1) % order.length];
    final fraction = ((q - a + 1) % 1) / ((b - a + 1) % 1);
    // A periodic C1 lift, with 0.13 separation at a crossing and no cut gaps.
    return (i.isEven ? 1 : -1) * .065 * math.cos(math.pi * fraction);
  }

  static KnotPoint point(double u) {
    final q = (origin + direction * u) % 1;
    final count = loomThread.length - 1;
    final index = q * count;
    final i = index.floor(), t = index - index.floor();
    final a = loomThread[(i - 1) % count], b = loomThread[i % count];
    final c = loomThread[(i + 1) % count], d = loomThread[(i + 2) % count];
    final p =
        (b * 2 +
            (c - a) * t +
            (a * 2 - b * 5 + c * 4 - d) * t * t +
            (b * 3 - a - c * 3 + d) * t * t * t) /
        2;
    return KnotPoint(p.dx, p.dy, depth(q));
  }
}
