import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/expandable_body.dart";
import "package:material_ui/material_ui.dart";

void main() {
  testWidgets(
    "wraps count toward the limit; toggling keeps the first line still",
    (t) async {
      // Ahem's 10px glyphs fit 10 to this column: 150 glyphs fit, 151 wrap.
      Future<void> show(int length) => t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 100,
              child: ListView(
                reverse: true,
                children: [
                  const SizedBox(height: 80),
                  ExpandableBody(
                    TextSpan(
                      text: "x" * length,
                      style: const TextStyle(
                        fontFamily: "Ahem",
                        fontSize: 10,
                        height: 1,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  const SizedBox(height: 800),
                ],
              ),
            ),
          ),
        ),
      );
      await show(150);
      expect(find.text("Show more"), findsNothing);
      await show(151);
      final body = find.byType(ExpandableBody);
      final top = t.getTopLeft(body).dy;
      final height = t.getSize(body).height;
      await t.tap(find.text("Show more"));
      await t.pumpAndSettle();
      expect(t.getTopLeft(body).dy, closeTo(top, .5));
      expect(t.getSize(body).height, greaterThan(height));
      await t.tap(find.text("Show less"));
      await t.pumpAndSettle();
      expect(t.getTopLeft(body).dy, closeTo(top, .5));
      expect(t.getSize(body).height, height);
    },
  );

  testWidgets("collapsing a scrolled tall message keeps its control visible", (
    t,
  ) async {
    final controller = ScrollController(initialScrollOffset: 1200);
    addTearDown(controller.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: controller,
            reverse: true,
            children: [
              const SizedBox(height: 1300),
              ExpandableBody(
                TextSpan(text: List.filled(120, "line").join("\n")),
              ),
              const SizedBox(height: 900),
            ],
          ),
        ),
      ),
    );
    final body = find.byType(ExpandableBody);
    final top = t.getTopLeft(body).dy;
    final more = find.text("Show more");
    final less = find.text("Show less");
    await t.tap(more);
    await t.pumpAndSettle();
    expect(t.getTopLeft(body).dy, closeTo(top, .5));

    await Scrollable.ensureVisible(t.element(less), alignment: .5);
    await t.pumpAndSettle();
    expect(
      t.getTopLeft(body).dy,
      lessThan(t.getTopLeft(find.byType(ListView)).dy),
    );
    final controlY = t.getCenter(less).dy;
    await t.tap(less);
    await t.pumpAndSettle();
    expect(more.hitTestable(), findsOneWidget);
    expect(t.getCenter(more).dy, closeTo(controlY, .5));
  });
}
