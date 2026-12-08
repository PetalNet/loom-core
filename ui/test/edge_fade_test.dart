import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/inbox.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  Future<void> show(WidgetTester t, MockLoom session, Widget home) async {
    await t.binding.setSurfaceSize(const Size(440, 500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
        child: MaterialApp(home: home),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder fadesAt(Alignment edge) => find.descendant(
    of: find.byType(ScrollEdgeFade),
    matching: find.byWidgetPredicate((w) {
      if (w is! DecoratedBox || w.decoration is! BoxDecoration) return false;
      final gradient = (w.decoration as BoxDecoration).gradient;
      return gradient is LinearGradient &&
          gradient.begin == edge &&
          gradient.colors.first.a == 1 &&
          gradient.colors.last.a == 0;
    }),
  );

  final top = fadesAt(Alignment.topCenter);
  final bottom = fadesAt(Alignment.bottomCenter);

  testWidgets("the sidebar fades both edges behind its controls", (
    t,
  ) async {
    final session = MockLoom();
    await show(t, session, Inbox(session: session));
    final viewport = t.getRect(find.byType(CustomScrollView));
    check(t.getRect(top).top).equals(viewport.top);
    check(t.getRect(bottom).bottom).equals(viewport.bottom);
    await t.tap(find.byTooltip("Search"));
    await t.pumpAndSettle();
    check(find.byType(ScrollEdgeFade)).findsNothing();
  });

  testWidgets("history fades below the header and above the composer", (
    t,
  ) async {
    final session = MockLoom();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await show(
      t,
      session,
      Conversation(
        session: session,
        person: person,
        initialRoom: person.routes.first.roomId,
        tick: () {},
      ),
    );
    final list = find.byWidgetPredicate(
      (w) => w is CustomScrollView && w.reverse,
    );
    check(t.getRect(top).top).equals(t.getRect(list).top);

    // History runs on under the composer (Eli 12-05, #155), and the edge is
    // there at rest, not only once scrolled up: nothing pops in.
    final composer = t.getRect(find.byType(TextField));
    check(t.getRect(list).bottom).isGreaterThan(composer.bottom);
    final rest = t.getRect(bottom);
    check(rest.bottom).equals(t.getRect(list).bottom);
    // At rest the newest message sits clear of the fade.
    final newest = find
        .descendant(of: list, matching: find.byType(RichText))
        .evaluate()
        .map((e) => t.getRect(find.byWidget(e.widget)).bottom)
        .where((y) => y < composer.top)
        .reduce((a, b) => a > b ? a : b);
    check(newest).isLessOrEqual(rest.top);
    // An eased ramp, not a linear two-stop fade that ends in a hard edge.
    final fade =
        (t.widget<DecoratedBox>(bottom).decoration as BoxDecoration).gradient!
            as LinearGradient;
    check(fade.colors.length).isGreaterThan(2);
    check(fade.colors.last.a).equals(0);

    final scroll = t.widget<CustomScrollView>(list).controller!;
    check(scroll.position.maxScrollExtent).isGreaterThan(260);
    scroll.jumpTo(260);
    await t.pumpAndSettle();
    check(t.getRect(bottom)).equals(rest);
    check(top).findsOne();

    scroll.jumpTo(0);
    await t.pumpAndSettle();
    check(top).findsOne();
    check(t.getRect(bottom)).equals(rest);
  });
}
