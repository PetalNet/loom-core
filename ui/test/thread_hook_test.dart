import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:legacy_checks/legacy_checks.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:material_ui/material_ui.dart";

void main() {
  testWidgets("extending a reply past its endpoint preserves bubble state", (
    t,
  ) async {
    Future<void> show({required bool onward}) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThreadLine(
            into: true,
            onward: onward,
            hook: !onward,
            x: 14,
            reach: 18,
            gap: 2,
            buildRow: (key) => ClipRRect(key: key, child: const TextField()),
          ),
        ),
      ),
    );
    await show(onward: false);
    await t.enterText(find.byType(TextField), "draft");
    await show(onward: true);
    check(find.text("draft")).findsOne();
    await show(onward: false);
    check(find.text("draft")).findsOne();
  });

  testWidgets(
    "hook ends at the bubble center, or row center without a bubble",
    (t) async {
      for (final attach in [true, false]) {
        await t.pumpWidget(
          MaterialApp(
            home: Center(
              child: ThreadLine(
                into: true,
                onward: false,
                hook: true,
                x: 14,
                reach: 18,
                gap: 2,
                buildRow: (key) => Padding(
                  padding: const EdgeInsets.only(top: 60),
                  child: SizedBox(
                    key: attach ? key : null,
                    width: 100,
                    height: 40,
                  ),
                ),
              ),
            ),
          ),
        );
        // `paints` has no checks equivalent; its pattern is a Matcher.
        check(t.renderObject<RenderBox>(find.byType(ThreadLine))).legacyMatcher(
          (paints..something(
                (method, args) =>
                    method == #drawPath &&
                    (args.first as Path).getBounds().bottom ==
                        (attach ? 80 : 50),
              ))
              as Matcher,
        );
      }
    },
  );
}
