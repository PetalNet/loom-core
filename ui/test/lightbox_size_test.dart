import "dart:async";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/lightbox.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/style.dart";

/// A solid w×h PNG, with a pHYs chunk for [dpi] when given.
Future<Uint8List> _png(int w, int h, {int? dpi}) async {
  final rec = ui.PictureRecorder();
  ui.Canvas(rec).drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = const Color(0xff3366cc),
  );
  final image = await rec.endRecording().toImage(w, h);
  final png = (await image.toByteData(format: ui.ImageByteFormat.png))!.buffer
      .asUint8List();
  if (dpi == null) return png;
  final perMetre = (dpi / .0254).round();
  final data = ByteData(9)
    ..setUint32(0, perMetre)
    ..setUint32(4, perMetre)
    ..setUint8(8, 1);
  final body = [...ascii("pHYs"), ...data.buffer.asUint8List()];
  final chunk = BytesBuilder()
    ..add((ByteData(4)..setUint32(0, 9)).buffer.asUint8List())
    ..add(body)
    ..add((ByteData(4)..setUint32(0, _crc(body))).buffer.asUint8List());
  // Right after IHDR (8-byte signature + 25-byte IHDR chunk).
  return Uint8List.fromList([
    ...png.sublist(0, 33),
    ...chunk.toBytes(),
    ...png.sublist(33),
  ]);
}

List<int> ascii(String s) => s.codeUnits;

int _crc(List<int> bytes) {
  var c = 0xffffffff;
  for (final b in bytes) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xffffffff;
}

class _Bytes extends MockLoom {
  new(this.bytes);
  final Uint8List bytes;
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async => bytes;
}

Future<Size> _shown(
  WidgetTester t,
  Uint8List png,
  int w,
  int h, {
  double dpr = 1,
}) async {
  t.view.devicePixelRatio = dpr;
  t.view.physicalSize = Size(1200 * dpr, 900 * dpr);
  addTearDown(t.view.reset);
  final Event e = (
    id: "p",
    roomId: "!r:x",
    eventId: "p",
    body: "shot.png",
    time: DateTime(2026),
    delivery: Delivery.received,
    readAt: null,
    // The lightbox caches bytes by source, so each image needs its own.
    media: MediaInfo(
      source: "p$w×$h@$dpr",
      filename: "shot.png",
      mimetype: "image/png",
      width: w,
      height: h,
    ),
    geo: null,
    html: null,
    reply: null,
    sender: "@a:x",
    senderName: null,
    senderAvatar: null,
    kind: "text",
    edited: false,
    readers: [],
    reactions: {},
    myReactions: {},
    tapbacks: {},
    rejected: null,
  );
  await t.runAsync(() async {
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Lightbox(
            session: _Bytes(png),
            items: [e],
            initial: 0,
            sender: (_) => "A",
            avatar: (_) => const SizedBox(),
            network: (_) => Network.matrix,
            reacts: (_) => true,
            onReply: (_) {},
            onReact: (_) {},
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await t.pump();
    }
  });
  await t.pump();
  // On screen, after the FittedBox scales it.
  return t.getRect(find.byType(Image).first).size;
}

void main() {
  test("a PNG's declared density becomes its scale", () async {
    final retina = await _png(4, 4, dpi: 144);
    check(declaredScale(retina)).equals(2);
    check(declaredScale(await _png(4, 4, dpi: 72))).equals(1);
    check(declaredScale(await _png(4, 4))).isNull();
    check(declaredScale(Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0]))).isNull();
    // No declaration: one image pixel is one device pixel.
    check(imageScale(await _png(4, 4), 3)).equals(3);
    check(imageScale(retina, 3)).equals(2);
  });

  testWidgets("a small image opens at its natural size, not upscaled", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(200, 150));
    check(await _shown(t, png!, 200, 150)).equals(const Size(200, 150));
  });

  testWidgets("a 2x screenshot on a 2x display shows at its 1x size", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(400, 300, dpi: 144));
    check(await _shown(t, png!, 400, 300, dpr: 2)).equals(const Size(200, 150));
  });

  testWidgets("a tall screenshot narrower than the page is not stretched", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(300, 900));
    final size = await _shown(t, png!, 300, 900);
    check(size.width).equals(300);
  });

  testWidgets("a large image still shrinks to fit", (t) async {
    final png = await t.runAsync(() => _png(2400, 1800));
    final size = await _shown(t, png!, 2400, 1800);
    check(size.width).isLessOrEqual(1200);
    check(size.height).isLessOrEqual(900);
  });
}
