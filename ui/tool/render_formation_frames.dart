// Renders the splash's logo formation (lib/knot/formation.dart), 0 to
// LOOM_FORMATION_UNTIL seconds (default formationEnd, 7.4 s), as PNG frames
// for the web page's first-paint video, plus formed.png (the knot at rest,
// for reduced motion):
//
//   LOOM_FORMATION_FRAMES=/tmp/formation flutter test tool/render_formation_frames.dart
//
// Optional: LOOM_FORMATION_WIDTH and LOOM_FORMATION_HEIGHT (pixels, default
// 960×540) and LOOM_FORMATION_FPS (default 30). The formation is painted at
// the splash's logical size (formationSize) and scaled to fit, on the
// splash's ground under the splash's glow, so the video matches what Flutter
// continues with pixel for pixel.
// Frame i is formation_NNNN.png at i / fps seconds.
import "dart:io";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/rendering.dart" show CustomPainter, RadialGradient;
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/components/knot/formation.dart";

const ground = ui.Color(0xff0a0a0a);

void main() {
  final env = Platform.environment;
  final out = env["LOOM_FORMATION_FRAMES"];
  final width = int.parse(env["LOOM_FORMATION_WIDTH"] ?? "960");
  final height = int.parse(env["LOOM_FORMATION_HEIGHT"] ?? "540");
  final fps = int.parse(env["LOOM_FORMATION_FPS"] ?? "30");
  final until = double.parse(env["LOOM_FORMATION_UNTIL"] ?? "$formationEnd");

  testWidgets(
    "render formation frames",
    skip: out == null,
    timeout: const Timeout(Duration(minutes: 30)),
    (tester) async {
      await tester.runAsync(() async {
        final dir = Directory(out!)..createSync(recursive: true);
        final scale = math.min(
          width / formationSize.width,
          height / formationSize.height,
        );
        Future<void> write(String name, CustomPainter painter) async {
          final recorder = ui.PictureRecorder();
          final canvas = ui.Canvas(recorder)
            ..drawColor(ground, ui.BlendMode.src)
            ..translate(
              (width - formationSize.width * scale) / 2,
              (height - formationSize.height * scale) / 2,
            )
            ..scale(scale);
          // lib/splash.dart's glow: a 300 dp circle centred on the splash's
          // column, whose top is the formation's; its centre sits 129 dp down.
          const glow = ui.Offset(160, 129);
          canvas.drawCircle(
            glow,
            150,
            ui.Paint()
              ..shader = const RadialGradient(
                colors: [ui.Color(0x142d6cf6), ui.Color(0x002d6cf6)],
                stops: [0, .7],
              ).createShader(ui.Rect.fromCircle(center: glow, radius: 150)),
          );
          painter.paint(canvas, formationSize);
          final picture = recorder.endRecording();
          final image = await picture.toImage(width, height);
          picture.dispose();
          try {
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            await File(
              "${dir.path}/$name",
            ).writeAsBytes(png!.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        }

        final frames = (until * fps).round() + 1;
        for (var i = 0; i < frames; i++) {
          await write(
            "formation_${i.toString().padLeft(4, "0")}.png",
            formationAt(i / fps, ground),
          );
        }
        await write("formed.png", formedKnot(ground));
        stdout.writeln("Wrote $frames frames at $width×$height, $fps fps.");
      });
    },
  );
}
