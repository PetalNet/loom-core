import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  final session = MockLoom();
  final person = session.book.contacts.firstWhere((p) => p.id == "ines");
  final room = person.routes.first.roomId;
  // The thread line runs in the face column, which only group chats have.
  final group = session.book.contacts.firstWhere((p) => p.id == "weekenders");
  Event event(String id, {ReplyQuote? reply, String? inRoom}) => (
    id: id,
    roomId: inRoom ?? room,
    eventId: id,
    body: id,
    time: DateTime(2026),
    delivery: Delivery.received,
    readAt: null,
    media: null,
    geo: null,
    reply: reply,
    sender: "@sender:example.org",
    senderName: null,
    senderAvatar: null,
    readers: [],
    reactions: {},
    myReactions: {},
    tapbacks: {},
    rejected: null,
  );
  final reply = event(
    "reply",
    reply: const ReplyQuote(eventId: "original", body: "quoted text"),
  );
  Future<void> show(
    WidgetTester t,
    List<Event> events, {
    Contact? who,
  }) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          accountProvider.overrideWithBuild((_, _) => session),
          mergedConversationProvider(
            session,
            (who ?? person).id,
          ).overrideWithValue(AsyncData(events.toIList())),
        ],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: who ?? person,
            initialRoom: events.first.roomId,
            tick: () {},
          ),
        ),
      ),
    );
  }

  testWidgets("a reply right under its original shows no quote", (t) async {
    final inGroup = group.routes.first.roomId;
    final groupReply = event(
      "reply",
      reply: const ReplyQuote(eventId: "original", body: "quoted text"),
      inRoom: inGroup,
    );
    await show(t, [event("original", inRoom: inGroup), groupReply], who: group);
    await t.pumpAndSettle();
    expect(find.text("quoted text"), findsNothing);
    await show(t, [
      event("original", inRoom: inGroup),
      event("between", inRoom: inGroup),
      groupReply,
    ], who: group);
    await t.pumpAndSettle();
    expect(find.text("quoted text"), findsOneWidget);
  });

  testWidgets("retapping a quote renews its flash, then fades in place", (
    t,
  ) async {
    await show(t, [event("original"), event("between"), reply]);
    await t.pumpAndSettle();
    final row = find
        .ancestor(
          of: find.text("original", findRichText: true),
          matching: find.byType(AnimatedContainer),
        )
        .first;
    double alpha() =>
        (t
                    .widget<DecoratedBox>(
                      find
                          .descendant(
                            of: row,
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration)
            .color!
            .a;
    final quote = find.text("quoted text");
    await t.tap(quote);
    await t.pumpAndSettle();
    expect(alpha(), greaterThan(0));
    await t.pump(const Duration(milliseconds: 650));
    await t.tap(quote);
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 600));
    expect(alpha(), greaterThan(0));
    await t.pump(const Duration(milliseconds: 650));
    await t.pump(const Duration(milliseconds: 150));
    expect(alpha(), greaterThan(0)); // Still fading, not a remounted row.
    await t.pumpAndSettle();
    expect(alpha(), 0);
  });
}
