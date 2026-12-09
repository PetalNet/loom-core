// Ported from Parker's Loom motion lab (NAS: /mnt/nas/Tooling/janet-202/loom/mac-Developer-Loom/Loom/examples/motion_lab/lib/painters.dart),
// with his approval, for the splash's formation. Only WeavePainter and its
// guide are kept; the tension/fall branch (failure >= 0, which reads the
// baked rod frames) and the lab's other painters are not ported.
// Parker's code is kept as written; these lints would restyle it.
// ignore_for_file: avoid_multiple_declarations_per_line, prefer_asserts_with_message

import "dart:math" as math;

import "package:flutter/widgets.dart";

import "knot_mesh.dart";
import "knot_model.dart";

double phase(double t, double start, double end) =>
    ((t - start) / (end - start)).clamp(0.0, 1.0);

// Loose strands flex into end-to-end joins, then feed along a fixed 3D guide.
// The logo forms by material travel, never by morphing points into the mark.
class WeavePainter extends CustomPainter {
  new(
    this.progress,
    this.ground, {
    required this.colors,
    this.circulation = 0,
    this.breeze = 0,
    this.breezeStrength = 0,
    this.detail = 1,
  }) : assert(detail >= 1 && detail <= 3);
  final double progress;

  /// Offline export tessellation; ordinary app drawing retains its default.
  final int detail;
  final double circulation;
  final double breeze, breezeStrength;
  final Color ground;
  final List<Color> colors;
  static _ThreadGuide? _cached;

  _ThreadGuide _guide(Size size) {
    if (_cached?.size != size) _cached = _ThreadGuide(size);
    return _cached!;
  }

  double get joined =>
      Curves.easeInOutCubic.transform(phase(progress, .02, .20));
  double get travel =>
      Curves.easeInOutSine.transform(phase(progress, .25, .96));

  Offset position(double u, int lane, Size size) {
    final guide = _guide(size);
    return guide.point(
      guide.entry * travel + guide.length * (lane + u) / colors.length,
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (colors.isEmpty) return;
    final guide = _guide(size);
    final mesh = ThreadMesh(
      radialSegments: 6 * detail,
    );
    final radius = guide.extent * LoomKnot.tubeRadius;
    final shift = guide.entry * travel;
    final gap = (radius + 5) * (1 - joined);
    final pieces = joined < 1 ? 5 : 1;
    for (var piece = 0; piece < pieces; piece++) {
      final start =
          shift + guide.length * piece / pieces + (piece > 0 ? gap : 0);
      final end =
          shift +
          guide.length * (piece + 1) / pieces -
          (piece < pieces - 1 ? gap : 0);
      final count = math.max(
        2,
        (384 * detail * (end - start) / guide.length).ceil(),
      );
      final points = <KnotPoint>[];
      final material = <double>[];
      for (var i = 0; i <= count; i++) {
        final d = start + (end - start) * i / count;
        final u = (d - shift) / guide.length;
        final wind =
            breezeStrength *
            (1 - Curves.easeInOutCubic.transform(phase(progress, .45, .96)));
        final wave = 2 * math.pi * breeze;
        final float = KnotPoint(
          math.sin(wave + u * math.pi * 6) * guide.extent * .014,
          (math.sin(wave + u * math.pi * 8) +
                  .22 * math.sin(wave * 2 - u * math.pi * 12)) *
              guide.extent *
              .035,
          0,
        );
        final route = guide.spacePoint(d);
        // Open tips at rest; curvature develops as adjacent ends approach.
        // One continuous wave passes through those joins and into the feed.
        final spine = pieces == 1
            ? route
            : KnotPoint.mix(guide.loosePoint(piece, u), route, joined);
        points.add(spine + float * wind);
        material.add(u - circulation);
      }
      mesh.add(
        points,
        material,
        colors,
        radius,
        closed: travel == 1 && pieces == 1,
        capRoundness: pieces == 1 ? 1 : math.min(1, gap / radius),
      );
    }
    mesh.paint(canvas);
  }

  @override
  bool shouldRepaint(WeavePainter old) =>
      old.detail != detail ||
      old.progress != progress ||
      old.circulation != circulation ||
      old.breeze != breeze ||
      old.breezeStrength != breezeStrength ||
      old.ground != ground ||
      old.colors != colors;
}

class _ThreadGuide {
  new(this.size) {
    extent = math.min(size.width * .66, size.height * .82);
    final center = Offset(size.width / 2, size.height / 2 - 5);
    final target = List.generate(961, (i) {
      final p = LoomKnot.point(i / 960);
      return KnotPoint(
        center.dx + p.x * extent,
        center.dy + p.y * extent,
        p.z * extent,
      );
    });
    var targetLength = 0.0;
    for (var i = 1; i < target.length; i++) {
      targetLength += (target[i] - target[i - 1]).length;
    }
    final r = math.min(size.height * .065, extent * .073);
    sourceRadius = r;
    final halfTurn = math.pi * r / 2;
    var run = targetLength / 5 - math.pi * r;
    var source = Path();
    late Offset sourceEnd;
    for (var attempt = 0; attempt < 2; attempt++) {
      final left = center.dx - run / 2, right = center.dx + run / 2;
      final top = center.dy - 4 * r;
      source = Path()..moveTo(left - halfTurn, top);
      for (var row = 0; row < 5; row++) {
        final y = top + row * 2 * r, x = row.isEven ? right : left;
        source.lineTo(row == 4 ? x + halfTurn : x, y);
        if (row < 4) {
          source.arcTo(
            Rect.fromCircle(center: Offset(x, y + r), radius: r),
            -math.pi / 2,
            row.isEven ? math.pi : -math.pi,
            false,
          );
        }
      }
      sourceEnd = Offset(right + halfTurn, top + 8 * r);
      run += (targetLength - source.computeMetrics().single.length) / 5;
    }
    final first = target.first;
    final tangent = target[1].xy - first.xy;
    final direction = tangent / tangent.distance;
    final bend = math.min(extent * .08, size.width - 16 - sourceEnd.dx);
    final turn = Offset(sourceEnd.dx, size.height - extent * .032 - 12);
    final c1 = sourceEnd + Offset(bend, 0), c2 = turn + Offset(bend, 0);
    final c3 = turn - Offset(extent * .12, 0);
    final c4 = first.xy - direction * extent * .14;
    final connector = Path()
      ..moveTo(sourceEnd.dx, sourceEnd.dy)
      ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, turn.dx, turn.dy)
      ..cubicTo(c3.dx, c3.dy, c4.dx, c4.dy, first.x, first.y);
    final sourceMetric = source.computeMetrics().single;
    final connectorMetric = connector.computeMetrics().single;
    void add(KnotPoint p) {
      cumulative.add(
        points.isEmpty ? 0 : cumulative.last + (p - points.last).length,
      );
      points.add(p);
    }

    for (var i = 0; i <= 640; i++) {
      final p = sourceMetric
          .getTangentForOffset(sourceMetric.length * i / 640)!
          .position;
      add(KnotPoint(p.dx, p.dy, -.16 * extent));
    }
    for (var i = 1; i <= 160; i++) {
      final u = i / 160;
      final p = connectorMetric
          .getTangentForOffset(connectorMetric.length * u)!
          .position;
      final lift = Curves.easeInOutCubic.transform(u);
      add(
        KnotPoint(p.dx, p.dy, -.16 * extent + (first.z + .16 * extent) * lift),
      );
    }
    entry = cumulative.last;
    for (var i = 1; i < target.length; i++) {
      add(target[i]);
    }
    length = cumulative.last - entry;
  }
  final Size size;
  final points = <KnotPoint>[];
  final cumulative = <double>[];
  late final double extent, entry, length, sourceRadius;
  KnotPoint loosePoint(int lane, double u) {
    final along = u * 5 - lane;
    return KnotPoint(
      size.width / 2 + (along - .5) * length / 5 * (lane.isEven ? 1 : -1),
      size.height / 2 - 5 + (lane - 2) * 2 * sourceRadius,
      -.16 * extent,
    );
  }

  KnotPoint spacePoint(double distance) {
    final d = distance.clamp(0.0, cumulative.last);
    var low = 0, high = cumulative.length - 1;
    while (high - low > 1) {
      final mid = (low + high) ~/ 2;
      if (cumulative[mid] < d) {
        low = mid;
      } else {
        high = mid;
      }
    }
    final span = cumulative[high] - cumulative[low];
    return KnotPoint.mix(
      points[low],
      points[high],
      span == 0 ? 0 : (d - cumulative[low]) / span,
    );
  }

  Offset point(double distance) => spacePoint(distance).xy;
}
