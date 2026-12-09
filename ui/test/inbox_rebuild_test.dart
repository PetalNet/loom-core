import "package:checks/checks.dart";
import "package:flutter/widgets.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/inbox.dart";
import "package:loom_ui_shell/main.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";

void main() {
  // #287: a finger on one chat row, such as the start of every scroll,
  // rebuilt the whole inbox. (Opening the chat may: it marks the row read.)
  testWidgets("pressing a chat row rebuilds that row, not the inbox", (
    t,
  ) async {
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => MockLoom())],
        child: const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
    final elements = t.allElements.length;

    var rebuilt = 0;
    var inbox = 0;
    debugOnRebuildDirtyWidget = (e, _) {
      rebuilt++;
      if (e.widget is Inbox) inbox++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    final press = await t.startGesture(
      t.getCenter(find.text("Here’s the track I meant.", findRichText: true)),
    );
    await t.pump();
    final onPress = rebuilt;
    await press.cancel();
    await t.pumpAndSettle();
    debugOnRebuildDirtyWidget = null;

    // Printed for the PR: elements in the tree, and rebuilt on press and in
    // total until the cancelled press settles.
    debugPrint(
      "inbox rebuild: $elements elements; press rebuilt $onPress, "
      "press and cancel $rebuilt, Inbox $inbox times",
    );
    check(inbox).equals(0);
  });
}
