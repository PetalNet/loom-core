// Ported from Parker's Loom motion lab (NAS: /mnt/nas/Tooling/janet-202/loom/mac-Developer-Loom/Loom/examples/motion_lab/lib/weave_motion.dart),
// with his approval, for the splash's formation. ThreadSettle (the
// lab's stop-to-rest) is not ported: the splash loops until it is replaced.

import "dart:math" as math;

import "package:flutter/physics.dart";

/// Gently picks up thread speed, then runs continuously at the same pace.
class ThreadLoading extends Simulation {
  new(this.speed);
  final double speed;
  static const pickup = .45;
  @override
  double x(double time) =>
      speed * (time - pickup * (1 - math.exp(-time / pickup)));
  @override
  double dx(double time) => speed * (1 - math.exp(-time / pickup));
  @override
  bool isDone(double time) => false;
}
