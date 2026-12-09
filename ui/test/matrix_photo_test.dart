import "dart:convert";

import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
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
    Widget faces(String? second) => ProviderScope(
      child: MaterialApp(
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

  // #287: every avatar stayed in memory for the life of the process. One
  // shown again within 30 s comes from memory; one gone longer is freed.
  testWidgets("a photo off screen for 30 s is freed, sooner is kept", (
    t,
  ) async {
    final session = _Counting();
    Widget app({required bool shown}) => ProviderScope(
      child: MaterialApp(
        home: shown
            ? MatrixPhoto(
                session: session,
                source: "a",
                size: 28,
                fallback: const Text("A"),
              )
            : const SizedBox(),
      ),
    );
    await t.pumpWidget(app(shown: true));
    await t.pumpAndSettle();
    check(find.byType(Image).evaluate()).length.equals(1);

    await t.pumpWidget(app(shown: false));
    await t.pump(const Duration(seconds: 20));
    await t.pumpWidget(app(shown: true));
    check(find.byType(Image).evaluate()).length.equals(1);
    check(session.fetches).equals(1);

    await t.pumpWidget(app(shown: false));
    await t.pump(const Duration(seconds: 31));
    await t.pumpWidget(app(shown: true));
    check(find.byType(Image).evaluate()).isEmpty();
    await t.pumpAndSettle();
    check(session.fetches).equals(2);
    check(find.byType(Image).evaluate()).length.equals(1);
  });
}

class _Counting extends MockLoom {
  int fetches = 0;
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
  }) async {
    fetches++;
    return base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=",
    );
  }
}
