import "package:flutter/gestures.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";
import "package:loom_ui_shell/zoom.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  late SharedPreferences prefs;
  Size? seen;
  Future<void> show(WidgetTester t) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [deviceSettingsProvider.overrideWithValue(prefs)],
        child: MaterialApp(
          builder: (_, child) => PinchZoom(enabled: true, child: child!),
          home: Row(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (c, box) {
                    seen = MediaQuery.sizeOf(c);
                    return const SizedBox.expand();
                  },
                ),
              ),
              // The right half zooms itself, like the lightbox.
              Expanded(
                child: ownPinch(InteractiveViewer(child: const SizedBox.expand())),
              ),
            ],
          ),
        ),
      ),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  testWidgets("a trackpad pinch scales the app and is kept", (t) async {
    await show(t);
    expect(seen, const Size(800, 600));
    t.binding.handlePointerEvent(
      const PointerScaleEvent(position: Offset(100, 100), scale: 2),
    );
    await t.pump();
    expect(seen, const Size(400, 300));
    expect(prefs.getDouble(PinchZoom.prefKey), 2);
    // A fresh start reads the kept zoom.
    await t.pumpWidget(const SizedBox());
    await show(t);
    expect(seen, const Size(400, 300));
  });

  testWidgets("a two-finger touch pinch zooms; near 100% snaps back", (
    t,
  ) async {
    await show(t);
    final a = await t.startGesture(const Offset(150, 300));
    final b = await t.startGesture(const Offset(250, 300));
    await a.moveTo(const Offset(100, 300));
    await b.moveTo(const Offset(300, 300));
    await t.pump();
    expect(seen, const Size(400, 300));
    await a.up();
    await b.up();

    // From 200%, a pinch to half the span lands at 100% exactly.
    final c = await t.startGesture(const Offset(100, 300));
    final d = await t.startGesture(const Offset(300, 300));
    await c.moveTo(const Offset(149, 300));
    await d.moveTo(const Offset(250, 300));
    await t.pump();
    expect(seen, const Size(800, 600));
    await c.up();
    await d.up();
  });

  testWidgets("a pinch on a viewer that zooms itself leaves the app", (
    t,
  ) async {
    await show(t);
    final a = await t.startGesture(const Offset(550, 300));
    final b = await t.startGesture(const Offset(650, 300));
    await a.moveTo(const Offset(500, 300));
    await b.moveTo(const Offset(700, 300));
    await t.pump();
    expect(seen, const Size(800, 600));
    await a.up();
    await b.up();
  });
}
