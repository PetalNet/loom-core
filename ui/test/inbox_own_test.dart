import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/main.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  test("the latest message is yours, read by someone, or theirs", () {
    RoomSummary room(String id, String sender, {bool read = false}) =>
        RoomSummary(
          faces: const [],
reactions: true,
          id: id,
          name: id,
          lastSender: sender,
          lastMessage: "hi",
          lastTs: BigInt.one,
          lastRead: read,
          unread: BigInt.zero,
          encrypted: true,
          network: "matrix",
          dmIdentifiers: const [],
          isDirect: true,
          markedUnread: false,
          invite: false,
          isSpace: false,
          isChannel: false,
          isBridgeBot: false,
          favourite: false,
          lowPriority: false,
          muted: false,
          archived: false,
        );
    final rows = PeopleBook([], {}, {}, fromRooms: true).inbox("@me:x", [
      room("!sent:x", "@me:x"),
      room("!read:x", "@me:x", read: true),
      room("!theirs:x", "@them:x", read: true),
    ]);
    Delivery of(String id) =>
        rows.firstWhere((r) => r.latest.roomId == id).latest.delivery;
    check(of("!sent:x")).equals(Delivery.sent);
    check(of("!read:x")).equals(Delivery.read);
    check(of("!theirs:x")).equals(Delivery.received);
  });

  testWidgets("your latest message leads its row with You:", (t) async {
    final session = MockLoom();
    final lev = session.book.contacts.firstWhere((p) => p.id == "lev");
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
        child: const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
    Finder row(String text) => find.text(text, findRichText: true);
    // The row merges its semantics, so look for the tick itself.
    final sent = find.byWidgetPredicate(
      (w) => w is Icon && w.semanticLabel == "Sent",
    );
    check(row("Here’s the track I meant.")).findsOne();
    check(sent).findsNothing();

    await session.sendText(roomId: lev.routes.first.roomId, body: "On it.");
    await t.pumpAndSettle();
    check(row("You: On it.")).findsOne();
    check(sent).findsOne();
  });

  testWidgets("channels sit under their server, else their network", (t) async {
    t.view.physicalSize = const Size(420, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => MockLoom())],
        child: const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip("Channels"));
    await t.pumpAndSettle();
    double y(String text) => t.getTopLeft(find.text(text).first).dy;
    // Recency alone puts Screenings (Google Chat) between the two Matrix
    // rooms and Edit suite above the Google Chat ones.
    final order = [
      "Field Notes",
      "Studio radio",
      "Darkroom",
      "Gear swap",
      "Matrix",
      "Weekend walks",
      "Listening room",
      "Google Chat",
      "Screenings",
      "Cutting Room",
      "Edit suite",
    ];
    for (final (a, b) in [
      for (var i = 1; i < order.length; i++) (order[i - 1], order[i]),
    ]) {
      check(y(a), because: "$a above $b").isLessThan(y(b));
    }
    check(find.text("Field Notes")).findsOne();
  });
}
