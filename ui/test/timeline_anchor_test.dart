import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:material_ui/material_ui.dart";

void main() {
  testWidgets("history you are reading holds still while messages arrive", (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(440, 500));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final session = MockLoom();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    final room = person.routes.first.roomId;
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: person,
            initialRoom: room,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final list = find.byWidgetPredicate(
      (w) => w is ScrollView && w.reverse,
    );
    final scroll = t.widget<ScrollView>(list).controller!;
    final viewport = t.getRect(list);
    // A message wholly on screen, found again by its words after rebuilds.
    Finder onScreen() => find
        .descendant(of: list, matching: find.byType(Text))
        .evaluate()
        .map((e) => (e.widget as Text).textSpan?.toPlainText() ?? (e.widget as Text).data)
        .where((s) => s != null && s.length > 12)
        .map((s) => find.text(s!, findRichText: true))
        .firstWhere((f) {
          if (f.evaluate().length != 1) return false;
          final r = t.getRect(f);
          return r.top > viewport.top + 40 && r.bottom < viewport.bottom - 40;
        });

    // Scrolled up and reading: a new message below must not move the page.
    scroll.jumpTo(scroll.position.minScrollExtent + 200);
    await t.pumpAndSettle();
    final reading = onScreen();
    final before = t.getRect(reading).top;
    await session.sendText(roomId: room, body: "Arrived while you read");
    await t.pumpAndSettle();
    check(t.getRect(reading).top).equals(before);

    // At the newest message: the next one comes into view.
    scroll.jumpTo(scroll.position.minScrollExtent);
    await t.pumpAndSettle();
    await session.sendText(roomId: room, body: "Arrived at the bottom");
    await t.pumpAndSettle();
    final fresh = t.getRect(find.text("Arrived at the bottom"));
    check(fresh.bottom).isLessOrEqual(viewport.bottom);
    check(fresh.top).isGreaterThan(viewport.top);
  });
}
