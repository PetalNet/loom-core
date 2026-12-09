import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/photo.dart";
import "package:material_ui/material_ui.dart";

void main() {
  // A reply's pill face has no source until its original loads, then gets
  // that sender's avatar, often already downloaded for their other rows.
  testWidgets("a face handed an avatar that is already loaded shows it", (
    t,
  ) async {
    final session = MockLoom();
    Widget faces(String? second) => MaterialApp(
      home: Column(
        children: [
          MatrixPhoto(
            session: session,
            source: "brick",
            size: 28,
            fallback: const Text("A"),
          ),
          MatrixPhoto(
            session: session,
            source: second,
            size: 28,
            fallback: const Text("B"),
          ),
        ],
      ),
    );
    await t.pumpWidget(faces(null));
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await t.pumpAndSettle();
    check(find.byType(Image).evaluate()).length.equals(1);

    await t.pumpWidget(faces("brick"));
    check(t.takeException()).isNull();
    check(find.byType(Image).evaluate()).length.equals(2);
  });
}
