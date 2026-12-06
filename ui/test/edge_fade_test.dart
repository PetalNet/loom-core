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
    expect(t.getRect(top).top, viewport.top);
    expect(t.getRect(bottom).bottom, viewport.bottom);
    await t.tap(find.byTooltip("Search"));
    await t.pumpAndSettle();
    expect(find.byType(ScrollEdgeFade), findsNothing);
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
    expect(t.getRect(top).top, t.getRect(list).top);

    // History runs on under the composer (Eli 12-05, #155), and the edge is
    // there at rest, not only once scrolled up: nothing pops in.
    final composer = t.getRect(find.byType(TextField));
    expect(t.getRect(list).bottom, greaterThan(composer.bottom));
    final rest = t.getRect(bottom);
    expect(rest.bottom, t.getRect(list).bottom);
    // At rest the newest message sits clear of the fade.
    final newest = find
        .descendant(of: list, matching: find.byType(RichText))
        .evaluate()
        .map((e) => t.getRect(find.byWidget(e.widget)).bottom)
        .where((y) => y < composer.top)
        .reduce((a, b) => a > b ? a : b);
    expect(newest, lessThanOrEqualTo(rest.top));
    // An eased ramp, not a linear two-stop fade that ends in a hard edge.
    final fade =
        (t.widget<DecoratedBox>(bottom).decoration as BoxDecoration).gradient!
            as LinearGradient;
    expect(fade.colors.length, greaterThan(2));
    expect(fade.colors.last.a, 0);

    final scroll = t.widget<CustomScrollView>(list).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(260));
    scroll.jumpTo(260);
    await t.pumpAndSettle();
    expect(t.getRect(bottom), rest);
    expect(top, findsOneWidget);

    scroll.jumpTo(0);
    await t.pumpAndSettle();
    expect(top, findsOneWidget);
    expect(t.getRect(bottom), rest);
  });
}
