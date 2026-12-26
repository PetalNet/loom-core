import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/features/conversation/application/timeline.dart";
import "package:loom_ui_shell/src/features/conversation/domain/sender_label.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/message_parts.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/pinned_banner.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/contacts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/network.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/unified_rooms.dart";
import "package:loom_ui_shell/src/features/openbubbles/data/backup.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/shared/shown_id.dart";
import "package:material_ui/material_ui.dart";

Event _event(
  String id, {
  required String roomId,
  String? sender,
  String? senderName,
  bool own = false,
  ReplyQuote? reply,
}) => Event(
  id: id,
  roomId: roomId,
  eventId: id,
  body: id,
  time: DateTime(2026),
  delivery: own ? Delivery.sent : Delivery.received,
  reply: reply,
  sender: sender,
  senderName: senderName,
);

void main() {
  test(
    "formatSenderId never strips tel: or mailto: handles to their scheme",
    () {
      check(formatSenderId("tel:+15551234567")).equals("+15551234567");
      check(formatSenderId("TEL:+15551234567")).equals("+15551234567");
      check(formatSenderId("mailto:alice@example.org"))
          .equals("alice@example.org");
      check(formatSenderId("MAILTO:alice@example.org"))
          .equals("alice@example.org");
      check(formatSenderId("@theo:example.org")).equals("theo");
      check(formatSenderId("tel:")).equals("");
      check(formatSenderId("mailto:")).equals("");
      check(formatSenderId(null)).equals("");
    },
  );

  test("an ID stands in for a name with nothing in it hidden, and never as "
      "another's", () {
    const ids = [
      "@noor:example.org",
      "@noor\u200B:example.org",
      "@no\u202Eor:example.org",
      r"@no\u{202e}or:example.org",
      "@no\u043Er:example.org",
      "@noor\u3164:example.org",
      "@noor\u{E01F0}:example.org",
      "@noor\n:example.org",
      "@noor :example.org",
    ];
    // As the core spells them.
    check(formatSenderId(ids[1])).equals(r"noor\u{200b}");
    check(formatSenderId(ids[3])).equals(r"no\u{5c}u{202e}or");
    check(formatSenderId(ids[6])).equals(r"noor\u{e01f0}");
    check(shownId(ids[2])).equals(r"@no\u{202e}or:example.org");
    check({for (final id in ids) formatSenderId(id)}).length.equals(ids.length);
    check({for (final id in ids) shownId(id)}).length.equals(ids.length);
    for (final id in ids) {
      check(RegExp(r"^[\x21-\x7E]+$").hasMatch(shownId(id))).equals(true);
    }
    // Only a Matrix ID is spelled out: a handle elsewhere may be a name.
    check(shownHandle("tel:+15551234567")).equals("tel:+15551234567");
    check(shownHandle("José")).equals("José");
    check(shownHandle(ids[1])).equals(shownId(ids[1]));
    check(shownHandle("!r\u202E:example.org"))
        .equals(r"!r\u{202e}:example.org");
  });

  test("a pin's sender without a name goes by their ID in the same way", () {
    check(
      pinSender(
        PinnedMessage(
          eventId: r"$pin",
          sender: "@no\u202Eor:example.org",
          isOwn: false,
          body: "Trail map",
          ts: BigInt.one,
        ),
      ),
    ).equals(r"no\u{202e}or");
  });

  test("eventSenderLabel preserves display names and cleans raw handles", () {
    check(
      eventSenderLabel(_event("a", roomId: "!r", sender: "tel:+15551234567")),
    ).equals("+15551234567");
    check(
      eventSenderLabel(
        _event("b", roomId: "!r", sender: "mailto:alice@example.org"),
      ),
    ).equals("alice@example.org");
    check(
      eventSenderLabel(
        _event(
          "c",
          roomId: "!r",
          sender: "tel:+15551234567",
          senderName: "tel:+15551234567",
        ),
      ),
    ).equals("+15551234567");
    check(
      eventSenderLabel(
        _event(
          "d",
          roomId: "!r",
          sender: "@petra:example.org",
          senderName: "@petra",
        ),
      ),
    ).equals("@petra");
  });

  test(
    "replyQuoteSenderName resolves contact names, cleaned handles, and self",
    () {
      const me = "@me:example.org";
      const telQuote = ReplyQuote(
        eventId: "m1",
        sender: "tel:+15551234567",
        body: "I'm doing cross stitch",
      );
      const mailtoQuote = ReplyQuote(
        eventId: "m2",
        sender: "mailto:alex@example.org",
        body: "See you soon",
      );

      // 1:1 DM with a saved contact resolves to their display name.
      check(
        replyQuoteSenderName(
          telQuote,
          me: me,
          groupRoom: false,
          peerName: "Maya Chen",
        ),
      ).equals("Maya Chen");

      // 1:1 DM without a contact name falls back to the cleaned phone/email,
      // never "tel" or "mailto".
      check(replyQuoteSenderName(telQuote, me: me, groupRoom: false))
          .equals("+15551234567");
      check(replyQuoteSenderName(mailtoQuote, me: me, groupRoom: false))
          .equals("alex@example.org");

      // Own messages omit the sender header (aligned as yours).
      check(
        replyQuoteSenderName(
          const ReplyQuote(eventId: "m3", sender: me, body: "Mine"),
          me: me,
          groupRoom: false,
          peerName: "Maya Chen",
        ),
      ).isNull();

      // Group chats never substitute the group's title for a member.
      check(
        replyQuoteSenderName(
          telQuote,
          me: me,
          groupRoom: true,
          peerName: "Weekenders",
        ),
      ).equals("+15551234567");
      check(
        replyQuoteSenderName(
          telQuote,
          me: me,
          groupRoom: true,
          original: _event(
            "m1",
            roomId: "!g",
            sender: "tel:+15551234567",
            senderName: "Maya Chen",
          ),
          peerName: "Weekenders",
        ),
      ).equals("Maya Chen");
      check(
        replyQuoteSenderName(
          const ReplyQuote(
            eventId: "m4",
            sender: "@theo:example.org",
            senderName: "Theo Ellis",
            body: "Hi",
          ),
          me: me,
          groupRoom: true,
          peerName: "Weekenders",
        ),
      ).equals("Theo Ellis");
    },
  );

  test(
    "replyBarSenderName maps own to You and DM Apple handles to contact name",
    () {
      check(
        replyBarSenderName(
          _event("own", roomId: "!dm", sender: "@me:example.org", own: true),
          groupRoom: false,
          peerName: "Maya Chen",
        ),
      ).equals("You");
      check(
        replyBarSenderName(
          _event(
            "peer",
            roomId: "!dm",
            sender: "tel:+15551234567",
            senderName: "+15551234567",
          ),
          groupRoom: false,
          peerName: "Maya Chen",
        ),
      ).equals("Maya Chen");
      check(
        replyBarSenderName(
          _event("nameless", roomId: "!dm"),
          groupRoom: false,
          peerName: "Maya Chen",
        ),
      ).isNull();
      check(
        replyBarSenderName(
          _event(
            "group",
            roomId: "!g",
            sender: "tel:+15551234567",
            senderName: "+15551234567",
          ),
          groupRoom: true,
          peerName: "Weekenders",
        ),
      ).equals("+15551234567");
    },
  );

  test(
    "OpenBubbles localEvents populates reply senderName without tel:/mailto:",
    () {
      const me = "@me:example.org";
      const ({String peer, String sender}) phoneRoute = (
        sender: "mailto:me@example.org",
        peer: "tel:+15551234567",
      );
      const ({String peer, String sender}) emailRoute = (
        sender: "mailto:me@example.org",
        peer: "mailto:alex@example.org",
      );
      final rows = <String, Wire>{
        "peer-msg": {
          "mine": false,
          "time": 1,
          "text": "I'm doing cross stitch",
        },
        "own-msg": {"mine": true, "time": 2, "text": "Nice!"},
        "reply-to-peer": {
          "mine": true,
          "time": 3,
          "text": "Show me!",
          "replyTo": "peer-msg",
        },
        "reply-to-own": {
          "mine": false,
          "time": 4,
          "text": "Thanks!",
          "replyTo": "own-msg",
        },
      };

      final List<Event> phoneEvents = localEvents(
        me,
        localRoomId(phoneRoute, null),
        phoneRoute,
        rows,
      );
      check(phoneEvents[2].reply!.sender).equals("tel:+15551234567");
      check(phoneEvents[2].reply!.senderName).equals("+15551234567");
      check(phoneEvents[3].reply!.sender).equals(me);
      check(phoneEvents[3].reply!.senderName).isNull();

      // One saved without its link finds it in the backup.
      final backup = Backup(
        skipped: 0,
        chats: [
          BackupChat(
            id: "iMessage;-;+15551234567",
            title: "+15551234567",
            messages: [
              for (final (id, answers) in [
                ("OWN-MSG", null),
                ("LOST", "OWN-MSG"),
              ])
                BackupMessage(
                  id: id,
                  sender: "+15551234567",
                  text: id,
                  mine: false,
                  time: DateTime.utc(2026),
                  hasAttachments: false,
                  replyTo: answers,
                ),
            ],
          ),
        ],
      );
      final Event found = localEvents(
        me,
        localRoomId(phoneRoute, null),
        phoneRoute,
        {
          ...rows,
          "lost": {"mine": false, "time": 5, "text": "Any time"},
        },
        replies: backupReplies(backup),
      ).last;
      check(found.reply!.eventId).equals("own-msg");
      check(found.reply!.body).equals("Nice!");
      final network = OpenBubblesNetwork()..backup = backup;
      addTearDown(network.dispose);
      final Event archived = archiveEvents(
        network,
        me,
        archiveRoomId(backup.chats.single),
      ).last;
      check(archived.reply!.eventId).equals("OWN-MSG");
      check(archived.reply!.body).equals("OWN-MSG");

      final List<Event> emailEvents = localEvents(
        me,
        localRoomId(emailRoute, null),
        emailRoute,
        rows,
      );
      check(emailEvents[2].reply!.sender).equals("mailto:alex@example.org");
      check(emailEvents[2].reply!.senderName).equals("alex@example.org");
    },
  );

  testWidgets("iMessage tel: reply quote shows contact name, never 'tel'", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = MockLoom();
    final Contact person = session.book.contacts.firstWhere(
      (p) => p.id == "ines",
    );
    final String room = person.routes.first.roomId;
    final List<Event> events = [
      _event(
        "orig",
        roomId: room,
        sender: "tel:+15551234567",
        senderName: "+15551234567",
      ),
      _event("between", roomId: room, sender: session.userId(), own: true),
      _event(
        "reply",
        roomId: room,
        sender: session.userId(),
        own: true,
        reply: const ReplyQuote(
          eventId: "orig",
          sender: "tel:+15551234567",
          body: "I'm doing cross stitch",
        ),
      ),
    ];

    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...previewOverrides(session),
          mergedConversationProvider(
            session,
            person.id,
          ).overrideWithValue(AsyncData(events.toIList())),
        ],
        child: MaterialApp(
          home: Conversation(person: person, initialRoom: room),
        ),
      ),
    );
    await t.pumpAndSettle();

    final Finder quote = find.byType(ReplyQuoteView);
    check(quote).findsOne();
    check(
      find.descendant(of: quote, matching: find.text("I'm doing cross stitch")),
    ).findsOne();
    check(find.descendant(of: quote, matching: find.text(person.name)))
        .findsOne();
    check(find.descendant(of: quote, matching: find.text("tel")))
        .findsNothing();
  });
}
