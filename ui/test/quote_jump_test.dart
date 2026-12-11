import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/preview.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  final session = MockLoom();
  final person = session.book.contacts.firstWhere((p) => p.id == "ines");
  final room = person.routes.first.roomId;
  final group = session.book.contacts.firstWhere((p) => p.id == "weekenders");
  Event event(
    String id, {
    ReplyQuote? reply,
    String? inRoom,
    MediaInfo? media,
  }) => (
    id: id,
    roomId: inRoom ?? room,
    eventId: id,
    body: id,
    time: DateTime(2026),
    delivery: Delivery.received,
    readAt: null,
    media: media,
    geo: null,
    html: null,
    reply: reply,
    sender: "@sender:example.org",
    senderName: null,
    senderAvatar: null,
    kind: "text",
    edited: false,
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
          ...previewOverrides(session),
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

  for (final intervening in [0, 4, 7]) {
    testWidgets("reply placement with $intervening intervening messages", (
      t,
    ) async {
      final inGroup = group.routes.first.roomId;
      await show(t, [
        event("original", inRoom: inGroup),
        for (var i = 0; i < intervening; i++)
          event("between $i", inRoom: inGroup),
        event(
          "reply",
          reply: const ReplyQuote(eventId: "original", body: "quoted text"),
          inRoom: inGroup,
        ),
      ], who: group);
      await t.pumpAndSettle();
      final body = find.text("reply", findRichText: true);
      final bubble = find.ancestor(of: body, matching: find.byType(ClipRRect));
      final preview = find.text("quoted text");
      check(bubble).findsOne();
      Finder arcsFor(String text) => find.ancestor(
        of: find.text(text, findRichText: true),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter != null,
        ),
      );
      check(arcsFor("reply")).findsOne();
      if (intervening == 0) {
        check(preview).findsNothing();
        check(arcsFor("original")).findsOne();
      } else {
        check(preview).findsOne();
        check(t.getBottomLeft(preview).dy).isLessThan(t.getTopLeft(bubble).dy);
        check(arcsFor("original")).findsNothing();
        check(arcsFor("between 0")).findsNothing();
        check(arcsFor("quoted text")).findsOne();
      }
    });
  }

  testWidgets("quote visibility follows the actual target, not the thread", (
    t,
  ) async {
    await show(t, [
      event("original"),
      event("first reply", reply: reply.reply),
      reply,
      event(
        "reply to reply",
        reply: const ReplyQuote(eventId: "reply", body: "reply"),
      ),
    ]);
    await t.pumpAndSettle();

    final preview = find.text("quoted text");
    check(preview).findsOne();
    check(t.getBottomLeft(preview).dy).isLessThan(
      t.getTopLeft(find.text("reply", findRichText: true)).dy,
    );
    check(t.getTopLeft(preview).dy).isGreaterThan(
      t.getBottomLeft(find.text("first reply", findRichText: true)).dy,
    );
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
    check(alpha()).isGreaterThan(0);
    await t.pump(const Duration(milliseconds: 650));
    await t.tap(quote);
    await t.pumpAndSettle();
    await t.pump(const Duration(milliseconds: 600));
    check(alpha()).isGreaterThan(0);
    await t.pump(const Duration(milliseconds: 650));
    await t.pump(const Duration(milliseconds: 150));
    check(alpha()).isGreaterThan(0); // Still fading, not a remounted row.
    await t.pumpAndSettle();
    check(alpha()).equals(0);
  });

  testWidgets("tapping a tile toggles its time and still opens it", (t) async {
    // A file with a thumbnail is a tile but not a lightbox photo, so a tap
    // opens the plain full-size view.
    const file = MediaInfo(
      source: "launch",
      thumbnail: "launch",
      filename: "report.pdf",
      mimetype: "application/pdf",
    );
    await show(t, [event("doc", media: file)]);
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await t.pump();
    final stamp = find.textContaining(
      "Received",
      findRichText: true,
      skipOffstage: false,
    );
    check(stamp).findsNothing();
    final navigator = t.state<NavigatorState>(find.byType(Navigator).first);
    Future<void> tapAndClose() async {
      await t.tap(find.byType(MediaView));
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
      check(find.text("report.pdf")).findsOne();
      navigator.pop();
      await t.pump();
      await t.pump(const Duration(milliseconds: 500));
    }

    await tapAndClose();
    check(stamp).findsOne();
    await tapAndClose();
    check(stamp).findsNothing();
  });

  testWidgets("a photo sent as a reply is a bare tile under its quote", (
    t,
  ) async {
    // #119: the quote sits above as a pill, so the photo needs no bubble.
    const photo = MediaInfo(
      source: "launch",
      filename: "launch.jpg",
      mimetype: "image/jpeg",
    );
    await show(t, [
      event("unrelated"),
      event(
        "photo",
        media: photo,
        reply: const ReplyQuote(eventId: "original", body: "quoted text"),
      ),
    ]);
    await t.pump();
    check(find.text("quoted text")).findsOne();
    check(t.widget<MediaView>(find.byType(MediaView)).radius).equals(20);
  });
}
