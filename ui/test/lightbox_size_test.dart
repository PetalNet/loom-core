import "dart:async";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:checks/checks.dart";
import "package:flutter/foundation.dart";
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
  Size viewport = const Size(1200, 900),
  bool multiple = false,
  String filename = "shot.png",
}) async {
  t.view.devicePixelRatio = dpr;
  t.view.physicalSize = viewport * dpr;
  addTearDown(t.view.reset);
  Event photo(String id) => (
    id: id,
    roomId: "!r:x",
    eventId: id,
    body: "shot.png",
    time: DateTime(2026),
    delivery: Delivery.received,
    readAt: null,
    // The lightbox caches bytes by source, so each image needs its own.
    media: MediaInfo(
      source: "$id$w×$h@$dpr",
      filename: filename,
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
            items: [photo("p"), if (multiple) photo("q")],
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
  // Leave room for all four buttons even with the test runner's Ahem font.
  const androidViewport = Size(540, 800);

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

  test("an @2x source hint is a fallback for missing PNG density", () async {
    final png = await _png(4, 4);
    check(imageScale(png, 3, source: "https://example.org/shot%402x.png?key=1"))
        .equals(2);
    check(
      imageScale(png, 3, source: "https://example.org/shot.png?key=@2x.png"),
    ).equals(3);
    check(imageScale(await _png(4, 4, dpi: 216), 1, filename: "shot@2x.png"))
        .equals(3);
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
    final png = await t.runAsync(() => _png(400, 800, dpi: 144));
    check(await _shown(t, png!, 400, 800, dpr: 2)).equals(const Size(200, 400));
  });

  testWidgets("a tall screenshot narrower than the page is not stretched", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(300, 900));
    final size = await _shown(t, png!, 300, 900);
    check(size.width).equals(300);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));

  testWidgets("a large image shrinks only enough to fit, without cropping", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(1800, 1600));
    check(await _shown(t, png!, 1800, 1600)).equals(const Size(1012.5, 900));
  });

  testWidgets("Android opens portrait screenshots at natural size", (t) async {
    final png = await t.runAsync(() => _png(360, 800));
    check(await _shown(t, png!, 360, 800, dpr: 3, viewport: androidViewport))
        .equals(const Size(120, 800 / 3));
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets("Android honors the @2x filename on a 3x screen", (t) async {
    final png = await t.runAsync(() => _png(360, 760));
    check(await _shown(t, png!, 360, 760, dpr: 3, filename: "shot@2x.png"))
        .equals(const Size(180, 380));
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets("one Android tap hides all photo controls and one shows them", (
    t,
  ) async {
    final png = await t.runAsync(() => _png(360, 760));
    final size = await _shown(
      t,
      png!,
      360,
      760,
      dpr: 3,
      viewport: androidViewport,
      multiple: true,
    );
    final photo = find.byType(Image).first;
    check(t.widget<Image>(photo).filterQuality).equals(FilterQuality.high);
    final controls = [
      find.byTooltip("Close"),
      find.byType(ListView),
      for (final label in ["Reply", "React", "Share", "Save"]) find.text(label),
    ];
    for (final control in controls) {
      expect(control.hitTestable(), findsOneWidget);
    }

    await t.tap(photo);
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    for (final control in controls) {
      expect(control.hitTestable(), findsNothing);
    }
    check(t.getRect(photo).size).equals(size);

    await t.tap(photo);
    await t.pump(const Duration(milliseconds: 350));
    await t.pumpAndSettle();
    for (final control in controls) {
      expect(control.hitTestable(), findsOneWidget);
    }

    // The single-tap recognizer must not consume double-tap zoom.
    Future<void> doubleTapPhoto() async {
      await t.tap(photo);
      await t.pump(const Duration(milliseconds: 60));
      await t.tap(photo);
      await t.pumpAndSettle();
    }

    await doubleTapPhoto();
    expect(find.text("2.5×"), findsOneWidget);
    check(t.widget<Image>(photo).filterQuality).equals(FilterQuality.none);
    await doubleTapPhoto();
    expect(find.text("2.5×"), findsNothing);
    check(t.widget<Image>(photo).filterQuality).equals(FilterQuality.high);
    expect(find.byTooltip("Close").hitTestable(), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));
}
