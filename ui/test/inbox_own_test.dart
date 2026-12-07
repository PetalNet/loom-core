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
    expect(of("!sent:x"), Delivery.sent);
    expect(of("!read:x"), Delivery.read);
    expect(of("!theirs:x"), Delivery.received);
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
    expect(row("Here’s the track I meant."), findsOneWidget);
    expect(sent, findsNothing);

    await session.sendText(roomId: lev.routes.first.roomId, body: "On it.");
    await t.pumpAndSettle();
    expect(row("You: On it."), findsOneWidget);
    expect(sent, findsOneWidget);
  });
}
