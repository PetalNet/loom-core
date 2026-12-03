import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  testWidgets("retapping a quote renews its flash, then fades in place", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = MockLoom();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    final room = person.routes.first.roomId;
    Event event(String id, {ReplyQuote? reply}) => (
      id: id,
      roomId: room,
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
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          accountProvider.overrideWithBuild((_, _) => session),
          mergedConversationProvider(session, person.id).overrideWithValue(
            AsyncData(
              [
                event("original"),
                event(
                  "reply",
                  reply: const ReplyQuote(
                    eventId: "original",
                    body: "quoted text",
                  ),
                ),
              ].toIList(),
            ),
          ),
        ],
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
