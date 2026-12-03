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
}
