import "dart:async";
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

  // Eli 12-09: photos came in about 5 s after the page, all together. Only
  // 8 loaded at once, so a busy screen arrived in waves of 8, one homeserver
  // round trip apart. Everything on one screen starts loading right away.
  testWidgets("a screenful of photos all start loading at once", (t) async {
    final session = _Hanging();
    await t.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Wrap(
            children: [
              for (var i = 0; i < 30; i++)
                MatrixPhoto(
                  session: session,
                  source: "photo$i",
                  size: 28,
                  fallback: Text("$i"),
                ),
            ],
          ),
        ),
      ),
    );
    await t.pump();
    check(session.started).equals(30);
  });
}

class _Hanging extends MockLoom {
  int started = 0;
  final never = Completer<List<int>>();
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
  }) {
    started++;
    return never.future;
  }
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
