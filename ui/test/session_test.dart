import "dart:async";
import "dart:convert";

import "package:checks/checks.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart" hide expect;
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/ago.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/location.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/onboarding.dart";
import "package:loom_ui_shell/photo.dart";
import "package:loom_ui_shell/preview.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/select_text.dart";
import "package:loom_ui_shell/src/app/app.dart" show LoomApp;
import "package:loom_ui_shell/style.dart";
import "package:shared_preferences/shared_preferences.dart";

ProviderContainer containerFor(MockLoom session) => ProviderContainer.test(
  overrides: [...previewOverrides(session)],
);

class _Counting extends MockLoom {
  final statuses = StreamController<String>.broadcast();
  int starts = 0;
  int lists = 0;
  int attempts = 0;
  final timelines = <String, int>{};
  @override
  Stream<String> startSync() {
    starts++;
    return statuses.stream;
  }

  @override
  Stream<List<RoomSummary>> rooms() {
    lists++;
    return super.rooms();
  }

  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) {
    timelines.update(roomId, (n) => n + 1, ifAbsent: () => 1);
    return super.timeline(roomId: roomId);
  }

  @override
  Future<void> sendText({required String roomId, required String body}) async {
    attempts++;
    throw StateError("offline");
  }
}

class _Replies extends MockLoom {
  final targets = <String>[];
  @override
  Future<void> reply({
    required String roomId,
    required String itemId,
    required String body,
  }) async => targets.add(itemId);
}

/// Media whose first download fails, as a photo can when it arrives while
/// its chat is open.
class _LateMedia extends MockLoom {
  int fetches = 0;
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async {
    if (fetches++ == 0) throw StateError("not ready");
    return base64Decode(
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=",
    );
  }
}

class _SameNames extends MockLoom {
  @override
  Stream<List<RoomSummary>> rooms() => Stream.value([
    for (final id in ["!one:x", "!two:x"])
      RoomSummary(
        faces: const [],
reactions: true,
        id: id,
        name: "Alex",
        unread: BigInt.one,
        previewSettled: true,
        lastRead: false,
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
      ),
  ]);
}

class _DelayedSend extends MockLoom {
  final sent = Completer<void>();
  @override
  Future<void> sendText({required String roomId, required String body}) =>
      sent.future;
}

class _Device extends Fake implements LoomSession, DeviceVerification {
  final status = Completer<E2eeStatus>();
  @override
  DeviceVerification get verification => this;
  @override
  Future<E2eeStatus> e2EeStatus() => status.future;
  @override
  String userId() => "@user:loom.test";
}

class _RunTimeline extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) => Stream.value([
    for (var i = 0; i < 9; i++)
      TimelineEntry(
        id: "run$i", sender: userId(), body: "fixture $i", isOwn: true, kind: "text",
        ts: BigInt.from(DateTime(2026, 12, 3, 23, 59 + i).millisecondsSinceEpoch),
        delivery: i == 4 ? "failed" : "sent", edited: false,
        reactions: i == 2 || i == 5 ? {"love": ["@peer:example.org"]} : {}, myReactions: const [], reactionStates: const {},
        reactionBridge: const {}, tapbacks: i == 5 ? const {"love": Tapback(step: "failed", retry: true)} : {},
        readBy: const [], readReceipts: i == 2 || i == 7 ? const [ReadReceipt(userId: "@theo:example.org")] : [],
      ),
  ]);
}

/// Theo's DM, where a bridge bot reads your message along with Theo.
class _BotReads extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) => Stream.value([
    TimelineEntry(
      id: "mine", sender: userId(), body: "Wht???", isOwn: true, kind: "text",
      ts: BigInt.from(DateTime(2026, 12, 8, 22, 22).millisecondsSinceEpoch),
      delivery: "sent", edited: false, reactions: const {}, myReactions: const [],
      reactionStates: const {}, reactionBridge: const {}, tapbacks: const {},
      readBy: const ["@theo:example.org", "@bridgebot:example.org"],
      readReceipts: const [
        ReadReceipt(userId: "@theo:example.org"),
        ReadReceipt(userId: "@bridgebot:example.org"),
      ],
    ),
  ]);
}

/// Studio radio, where someone who hasn't written reads your message and
/// the room's members arrive only after the chat opens.
class _LateMembers extends MockLoom {
  final members = Completer<List<Typer>>();

  @override
  Future<List<Typer>> mentionCandidates({required String roomId}) =>
      members.future;

  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) => Stream.value([
    TimelineEntry(
      id: "mine", sender: userId(), body: "Who's in?", isOwn: true, kind: "text",
      ts: BigInt.from(DateTime(2026, 12, 9, 22).millisecondsSinceEpoch),
      delivery: "sent", edited: false, reactions: const {}, myReactions: const [],
      reactionStates: const {}, reactionBridge: const {}, tapbacks: const {},
      readBy: const ["@ava:example.org"],
      readReceipts: const [ReadReceipt(userId: "@ava:example.org")],
    ),
  ]);
}

/// A chat with no messages at all, back to its start.
class _EmptyChat extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.value(const []);
}

/// Theo's DM with a long history that new messages keep arriving in.
class _Growing extends MockLoom {
  final _more = StreamController<List<TimelineEntry>>.broadcast();
  List<TimelineEntry> _entries = [for (var i = 0; i < 60; i++) _entry(i)];

  static TimelineEntry _entry(int i) => TimelineEntry(
    id: "g$i", sender: i.isEven ? "@theo:example.org" : "@user:loom.test",
    senderName: "Theo", body: "growing $i", isOwn: i.isOdd, kind: "text",
    ts: BigInt.from(DateTime(2026, 12, 8, 20).millisecondsSinceEpoch + i * 60000),
    delivery: "sent", edited: false, reactions: const {}, myReactions: const [],
    reactionStates: const {}, reactionBridge: const {}, tapbacks: const {},
    readBy: const [], readReceipts: const [],
  );

  void add(int n) {
    _entries = [..._entries, for (var i = 0; i < n; i++) _entry(_entries.length + i)];
    _more.add(_entries);
  }

  final typers = StreamController<List<Typer>>.broadcast();

  @override
  Stream<List<Typer>> typing({required String roomId}) => typers.stream;

  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.multi((sink) {
        sink.add(_entries);
        final sub = _more.stream.listen(sink.add);
        sink.onCancel = sub.cancel;
      });
}

class _PeerRun extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) => Stream.value([
    for (final i in [1, 2]) TimelineEntry(
      id: "peer$i", sender: "@peer:example.org", senderName: "Peer", senderAvatar: "grass",
      body: "bubble $i", isOwn: false, kind: "text", ts: BigInt.from(i * 1000),
      edited: false, reactions: const {}, myReactions: const [], reactionStates: const {},
      reactionBridge: const {}, tapbacks: const {}, readBy: const [], readReceipts: const [],
    ),
  ]);
}

void main() {
  ageTests();
  testWidgets("DM rows omit identity; groups bookend the same sender run", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _PeerRun();
    for (final id in ["theo", "weekenders"]) {
      final p = s.book.contacts.firstWhere((p) => p.id == id);
      await tester.pumpWidget(ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(key: ValueKey(id), session: s, person: p, tick: () {})),
      ));
      await tester.pumpAndSettle();
      final name = find.text("Peer");
      final face = find.descendant(of: find.byType(CustomScrollView), matching: find.byType(MatrixPhoto));
      check(find.text("bubble 1")).findsOne();
      check(find.text("bubble 2")).findsOne();
      if (id == "theo") {
        check(name).findsNothing();
        check(face).findsNothing();
      } else {
        check(name).findsOne();
        check(face).findsOne();
        check(tester.getBottomLeft(name).dy).isLessThan(tester.getTopLeft(find.text("bubble 1")).dy);
        check(tester.getCenter(face).dy).isGreaterThan(tester.getBottomLeft(find.text("bubble 1")).dy);
      }
    }
  });

  test("Beeper protocol aliases resolve to bundled network marks", () async {
    for (final (id, expected) in [
      ("gmessages-sms", Network.messages), ("gmessages-rcs", Network.messages),
      ("gvoice", Network.voice), ("instagramgo", Network.instagram), ("meta", Network.messenger),
      ("facebookgo", Network.messenger), ("sh-unknown", Network.bridge),
    ]) {
      check(networkOf(id)).equals(expected);
    }
    for (final n in Network.values) {
      check((await rootBundle.load("assets/badges/${n.badge}")).lengthInBytes).isGreaterThan(0);
    }
  });
  testWidgets("verification belongs to this device, not the account", (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Future<void> show(_Device session) async {
      await tester.pumpWidget(ProviderScope(
        overrides: [deviceSettingsProvider.overrideWithValue(prefs)],
        child: MaterialApp(home: VerifyGate(session: session, child: const Text("inbox"))),
      ));
      await tester.pump();
    }
    E2eeStatus status(String id, bool verified) => E2eeStatus(deviceId: id,
        recovery: "unknown", backup: "unknown", crossSigningComplete: verified, deviceVerified: verified);
    await show(_Device()..status.complete(status("first", true)));
    check(find.text("inbox")).findsOne();
    final second = _Device();
    await show(second);
    check(find.text("inbox")).findsNothing();
    second.status.complete(status("second", false));
    await tester.pump();
    check(find.text("Unlock your messages")).findsOne();
    await tester.tap(find.text("Skip for now"));
    await tester.pump();
    check(find.text("inbox")).findsOne();
    await show(_Device()..status.complete(status("second", false)));
    check(find.text("inbox")).findsOne();
    final offline = _Device();
    await show(offline);
    offline.status.completeError(StateError("offline"));
    await tester.pump();
    check(find.text("inbox")).findsOne();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets("a reply to a photo quotes it with a thumbnail, not an emoji", (
    tester,
  ) async {
    await tester.pumpWidget(ProviderScope(child: MaterialApp(home: Scaffold(body: ReplyQuoteView(
      quote: const ReplyQuote(
        eventId: r"$photo", sender: "@ava:example.org", senderName: "Ava",
        body: "📷 Photo",
        media: MediaInfo(source: "launch", filename: "launch.jpg", mimetype: "image/jpeg"),
      ),
      name: "Ava", hue: Colors.blue, session: MockLoom(),
    )))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    check(find.text("Photo")).findsOne();
    check(find.text("📷 Photo")).findsNothing();
    check(find.descendant(of: find.byType(QuoteThumb), matching: find.byType(Image))).findsOne();
  });
  test("a quoted file or untyped video is named for what it is", () {
    check(
      QuoteThumb.label(
        const MediaInfo(source: "s", thumbnail: "t", filename: "report.pdf"),
      ),
    ).equals("report.pdf");
    check(
      QuoteThumb.label(
        MediaInfo(
          source: "s",
          thumbnail: "t",
          filename: "clip",
          durationMs: BigInt.from(6000),
        ),
      ),
    ).equals("Video");
    check(
      QuoteThumb.label(
        const MediaInfo(source: "s", filename: "a.png", mimetype: "image/png"),
      ),
    ).equals("Photo");
  });
  testWidgets("posterless video fits its bubble and opens on tap", (
    tester,
  ) async {
    const video = MediaInfo(
      source: "fixture",
      filename: "clip.mp4",
      mimetype: "video/mp4",
      width: 400,
      height: 300,
    );
    var opened = false;
    await tester.pumpWidget(
      ProviderScope(child: MaterialApp(
        home: Center(
          child: SizedBox(
            width: 160,
            child: MediaView(
              session: MockLoom(),
              media: video,
              onOpen: () => opened = true,
            ),
          ),
        ),
      )),
    );
    check(tester.getSize(find.byType(MediaView))).equals(const Size(160, 120));
    await tester.tap(find.byIcon(Symbols.play_arrow_rounded));
    check(opened).isTrue();
  });
  testWidgets("a photo whose download fails retries without reopening the chat", (
    tester,
  ) async {
    final s = _LateMedia();
    await tester.pumpWidget(
      ProviderScope(child: MaterialApp(
        home: MediaView(
          session: s,
          media: const MediaInfo(source: "photo", filename: "photo.png", mimetype: "image/png"),
        ),
      )),
    );
    await tester.pump();
    check(find.byIcon(Symbols.broken_image_rounded)).findsOne();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    check(s.fetches).equals(2);
    check(find.byIcon(Symbols.broken_image_rounded)).findsNothing();
    check(find.byType(Image)).findsOne();
  });
  testWidgets("only a Matrix DM omits the header network badge", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = MockLoom();
    for (final id in ["weekenders", "theo"]) {
      final person = s.book.contacts.firstWhere((p) => p.id == id);
      await tester.pumpWidget(ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(key: ValueKey(id), session: s, person: person, tick: () {})),
      ));
      await tester.pumpAndSettle();
      final header = find.descendant(of: find.byType(AppBar), matching: find.byType(Avatar));
      final badge = find.descendant(of: header, matching: find.byType(Mark));
      check(badge.evaluate().length).equals(id == "weekenders" ? 1 : 0);
    }
  });
  testWidgets("bubbles tuck only across adjacent edges in a run", (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1100);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _RunTimeline();
    final dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(home: Conversation(session: s, person: dm, tick: () {})),
    ));
    await tester.pumpAndSettle();
    // Midnight before 1, reactions above 2 and 5, failed send at 4,
    // failed reaction under 5, visible DM receipt under 7 (not 2).
    BorderRadius corners(int i) {
      final clip = tester.widget<ClipRRect>(find.ancestor(
        of: find.text("fixture $i"), matching: find.byType(ClipRRect),
      ).first);
      return clip.borderRadius.resolve(TextDirection.ltr);
    }
    check(find.text("Retry")).findsOne();
    check(find.textContaining("Seen by ")).findsOne();
    for (var i = 0; i < 9; i++) {
      final radius = corners(i);
      check(radius.topRight.x).equals(i == 3 || i == 7 ? 6 : 20);
      check(radius.bottomRight.x).equals(i == 2 || i == 6 ? 6 : 20);
    }
    // Opening metadata inserts a footer into the otherwise flush 2–3 pair.
    for (final r in <double>[20, 6]) {
      await tester.tap(find.text("fixture 2"));
      await tester.pumpAndSettle();
      check(corners(2).bottomRight.x).equals(r);
      check(corners(3).topRight.x).equals(r);
    }
  });
  // Eli 12-08: "Seen by Parker Hasenkamp and Parker Hasenkamp". A DM named
  // every reader it had no member name for after the person.
  testWidgets("a DM's Seen by names only its people", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _BotReads();
    final dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(home: Conversation(session: s, person: dm, tick: () {})),
    ));
    await tester.pumpAndSettle();
    check(find.text("Seen by ${dm.name}")).findsOne();
  });
  // #291: a reader first shows by their ID, then by name once the room's
  // members load. The old row cache kept the ID-named row.
  testWidgets("Seen by names update once the members load", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _LateMembers();
    final studio = s.book.contacts.firstWhere((p) => p.id == "studio");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(
        home: Conversation(session: s, person: studio, tick: () {}),
      ),
    ));
    await tester.pumpAndSettle();
    check(find.text("Seen by ava")).findsOne();
    s.members.complete(const [Typer(userId: "@ava:example.org", name: "Ava Stone")]);
    await tester.pumpAndSettle();
    check(find.text("Seen by Ava Stone")).findsOne();
  });
  // The open time under a group bubble started in the face column, over
  // the thread line ("Received … · Matrix", 12-10).
  testWidgets("a group bubble's time starts at the bubble", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = MockLoom();
    final studio = s.book.contacts.firstWhere((p) => p.id == "studio");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(
        home: Conversation(session: s, person: studio, tick: () {}),
      ),
    ));
    await tester.pumpAndSettle();
    final text = find.textContaining("Putting this one on repeat", findRichText: true);
    await tester.tap(text);
    await tester.pumpAndSettle();
    final bubble = tester.getRect(
      find.ancestor(of: text, matching: find.byType(ClipRRect)).first,
    );
    final time = tester.getRect(
      find.textContaining("Received", findRichText: true).last,
    );
    check(time.left).isGreaterOrEqual(bubble.left);
  });
  // #330: a chat with nothing in it says so instead of looking blank.
  testWidgets("an empty chat says no messages yet", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _EmptyChat();
    final dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(home: Conversation(session: s, person: dm, tick: () {})),
    ));
    await tester.pumpAndSettle();
    check(find.text("No messages yet")).findsOne();
  });
  // Eli 12-08: most of Homelab showed "Couldn't show this message". Rows
  // that arrived after the chat opened were cached with the newer-rows
  // sliver's context; someone starting to type inserts the typing sliver
  // ahead of it, which replaces that sliver, and a cached row built again
  // later looked up through the old, unmounted one.
  testWidgets("new rows still draw when someone starts typing", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final s = _Growing();
    final dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(s)],
      child: MaterialApp(home: Conversation(session: s, person: dm, tick: () {})),
    ));
    await tester.pumpAndSettle();
    s.add(30);
    await tester.pumpAndSettle();
    s.typers.add([const Typer(userId: "@theo:example.org", name: "Theo")]);
    // The typing dots never settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    s.typers.add([]);
    await tester.pumpAndSettle();
    // Off screen and back: the rows are built again from the cache.
    final list = find.byType(Scrollable).first;
    await tester.drag(list, const Offset(0, 4000));
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -8000));
    await tester.pumpAndSettle();
    check(find.text("growing 89")).findsOne();
    check(find.text("Couldn't show this message")).findsNothing();
  });
  testWidgets("pins preview only unread messages from others", (tester) async {
    final session = MockLoom();
    const milo = "!milo-discord:example.org";
    const ownMessage = "I'll bring the prints.";
    const readPreview = "Recorder’s ready.";
    const unreadPreview = "Found it!";

    // Iris still has an unread when the latest message becomes our own.
    await session.sendText(
      roomId: "!iris-discord:example.org",
      body: ownMessage,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: const LoomApp(),
      ),
    );
    await tester.pumpAndSettle();

    check(find.text("Milo")).findsOne();
    check(find.text("Theo")).findsOne();
    check(find.text("Iris")).findsOne();
    check(find.text(unreadPreview)).findsOne();
    check(find.text(readPreview)).findsNothing();
    check(find.text(ownMessage)).findsNothing();

    await session.markRead(roomId: milo);
    await tester.pumpAndSettle();
    check(find.text("Milo")).findsOne();
    check(find.text(unreadPreview)).findsNothing();

    // Unpinned rows keep their preview line.
    check(find.text("Here’s the track I meant.")).findsOne();
  });

  testWidgets(
    "last chat clears the floating bar; Low and Archive are in Search",
    (tester) async {
      tester.view.devicePixelRatio = 450 / 160;
      tester.view.physicalSize = const Size(1080, 2340);
      addTearDown(tester.view.reset);
      final session = MockLoom();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [...previewOverrides(session)],
          child: const LoomApp(),
        ),
      );
      await tester.pumpAndSettle();
      final scroll = find.byType(CustomScrollView);
      await tester.fling(scroll, const Offset(0, -1300), 2400);
      await tester.pumpAndSettle();
      final last = tester.getRect(
        find.widgetWithText(InkWell, "Ruth Finn").first,
      );
      final fab = tester.getRect(find.byType(FloatingActionButton));
      check(last.bottom).isLessOrEqual(fab.top);
      check(find.text("Low")).findsNothing();
      await tester.tap(find.byTooltip("Search"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Low"));
      await tester.pumpAndSettle();
      check(find.text("Rowan Chen")).findsOne();
      await tester.tap(find.text("Archive"));
      await tester.pumpAndSettle();
      check(find.text("Alex Bell")).findsOne();
      check(find.text("Rowan Chen")).findsNothing();
    },
  );
  test(
    "All hides only the selected network; its setting survives reopening",
    () async {
      SharedPreferences.setMockInitialValues({});
      final store = await SharedPreferences.getInstance();
      final s = MockLoom();
      ProviderContainer open() => ProviderContainer.test(
        overrides: [
          deviceSettingsProvider.overrideWithValue(store),
          ...previewOverrides(s),
        ],
      );
      final c = open();
      final all = c.listen(inboxRowsProvider(s, all: true), (_, _) {});
      final chats = c.listen(inboxRowsProvider(s), (_, _) {});
      await c.read(roomListProvider(s).future);
      await c
          .read(networkOptionsProvider(Network.chat).notifier)
          .change(NetworkOption.inAll, enabled: false);
      check(
        all.read().requireValue.map((r) => r.contact.id),
      ).not((it) => it.contains("june"));
      check(chats.read().requireValue.map((r) => r.contact.id))
          .contains("june");
      check(
        all
            .read()
            .requireValue
            .singleWhere((r) => r.contact.id == "ines")
            .latest
            .roomId,
      ).equals("!ines-discord:example.org");
      check(
        open().read(networkOptionsProvider(Network.chat)),
      ).not((it) => it.contains(NetworkOption.inAll));
    },
  );
  testWidgets("reopening a room restores only its own unsent draft", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final session = MockLoom();
    final p = session.book.contacts.firstWhere((p) => p.id == "ines");
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    Future<void> open(String room) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            deviceSettingsProvider.overrideWithValue(store),
            ...previewOverrides(session),
          ],
          child: MaterialApp(
            home: Conversation(
              key: ValueKey(room),
              session: session,
              person: p,
              initialRoom: room,
              tick: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final field = find.byType(TextField);
    await open(p.routes.first.roomId);
    await tester.enterText(field, "Unsent on first route");
    await open(p.routes.last.roomId);
    check(tester.widget<TextField>(field).controller!.text).equals("");
    await open(p.routes.first.roomId);
    check(tester.widget<TextField>(field).controller!.text)
        .equals("Unsent on first route");
  });
  testWidgets("a reply draft from an earlier session reaches its original", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final store = await SharedPreferences.getInstance();
    final session = _Replies();
    final p = session.book.contacts.firstWhere((p) => p.id == "theo");
    final room = p.routes.single.roomId;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    // Item IDs only hold for one timeline session; the event ID does not change.
    RoomDrafts(store, session.userId()).write(room, "On it", (
      roomId: room, id: "item-from-last-session", eventId: r"$photo",
      body: "Photo", time: DateTime(2026, 12, 6), delivery: Delivery.received,
      readAt: null, reactions: {}, media: null, reply: null, readers: [],
      rejected: null, myReactions: {}, tapbacks: {}, geo: null, html: null, sender: null,
      senderName: null, senderAvatar: null, kind: "text", edited: false,
    ));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        deviceSettingsProvider.overrideWithValue(store),
        ...previewOverrides(session),
      ],
      child: MaterialApp(home: Conversation(
        session: session, person: p, initialRoom: room, tick: () {},
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip("Send message"));
    await tester.pumpAndSettle();
    check(session.targets).deepEquals([r"$photo"]);
  });
  test("a reply draft saved without an event ID keeps only its text", () async {
    SharedPreferences.setMockInitialValues({
      // The format earlier builds wrote: no "eid" on the reply.
      "flutter.draft.${jsonEncode(["@me:x", "!room:x"])}": jsonEncode({
        "text": "On it",
        "reply": {
          "id": "item-from-last-session",
          "room": "!room:x",
          "body": "Photo",
          "ts": 0,
          "d": "received",
        },
      }),
    });
    final store = await SharedPreferences.getInstance();
    final draft = RoomDrafts(store, "@me:x").read("!room:x");
    check(draft.text).equals("On it");
    check(draft.reply).isNull();
  });
  testWidgets("completing a shortcode preserves text after the cursor", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"), (_) async => null,
    );
    final session = MockLoom();
    final person = session.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(ProviderScope(
      overrides: [...previewOverrides(session)],
      child: MaterialApp(home: Conversation(
        session: session, person: person, initialRoom: person.routes.single.roomId, tick: () {},
      )),
    ));
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(const TextEditingValue(
      text: "Hi :thumbsup everyone", selection: TextSelection.collapsed(offset: 12),
    ));
    await tester.pump();
    await tester.tap(find.text("👍 :thumbsup:"));
    await tester.pumpAndSettle();
    final value = tester.widget<TextField>(field).controller!.value;
    check(value.text).equals("Hi 👍 everyone");
    check(value.selection.baseOffset).equals("Hi 👍".length);
  });
  testWidgets("a late send completion cannot clear the other route draft", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _DelayedSend();
    final p = s.book.contacts.firstWhere((p) => p.id == "ines");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(
          home: Conversation(
            session: s,
            person: p,
            initialRoom: p.routes
                .firstWhere((r) => r.network == Network.chat)
                .roomId,
            tick: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), "Same text");
    await tester.pump();
    await tester.tap(find.byTooltip("Send message"));
    await tester.pump();
    await tester.tap(find.byTooltip("Send via Google Chat"));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Discord").last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), "Same text");
    await tester.pump();
    s.sent.complete();
    await tester.pumpAndSettle();
    check(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
    ).equals("Same text");
  });
  test(
    "without identity metadata, equal display names stay separate",
    () async {
      final book = PeopleBook([], {}, {}, fromRooms: true);
      final s = _SameNames();
      final rows = book.inbox(s.userId(), await s.rooms().first);
      check(
        rows.map((r) => r.contact.routes.single.roomId),
      ).unorderedEquals(["!one:x", "!two:x"]);
      check(rows.map((r) => r.unread)).deepEquals([1, 1]);
    },
  );
  test("bridged DMs merge on an exact phone or email, never a username", () {
    RoomSummary dm(
      String id,
      String name,
      int ts,
      String network,
      List<String> ids, {
      bool direct = true,
      bool archived = false,
    }) => RoomSummary(
      faces: const [],
reactions: true,
      id: id,
      name: name,
      lastTs: BigInt.from(ts),
      lastRead: false,
      unread: BigInt.one,
      previewSettled: true,
      encrypted: true,
      network: network,
      dmIdentifiers: ids,
      isDirect: direct,
      markedUnread: false,
      invite: false,
      isSpace: false,
      isChannel: false,
      isBridgeBot: false,
      favourite: false,
      lowPriority: false,
      muted: false,
      archived: archived,
    );
    final book = PeopleBook([], {}, {}, fromRooms: true);
    final rows = book.inbox("@me:x", [
      dm("!voice:x", "Robin", 10, "gvoice", ["tel:+1 (314) 555-0100"]),
      dm("!chat:x", "Robin Vale", 20, "googlechat", [
        "mailto:Robin@Example.com",
        "tel:+13145550100",
        "instagram:robin",
      ]),
      dm("!ig:x", "Robin", 30, "instagramgo", ["instagram:robin"]),
      dm("!group:x", "Robin's group", 5, "googlechat", [
        "tel:+13145550100",
      ], direct: false),
    ]);
    final merged = rows.singleWhere((r) => r.contact.routes.length > 1);
    check(
      merged.contact.routes.map((r) => (r.roomId, r.network)),
    ).unorderedEquals([
      ("!voice:x", Network.voice),
      ("!chat:x", Network.chat),
    ]);
    // The core ranked Voice first even though Chat's clock is later.
    check(merged.contact.name).equals("Robin");
    check(rows.first.latest.roomId).equals("!voice:x");
    check(rows.first.latest.time.millisecondsSinceEpoch).equals(10);
    check(merged.unread).equals(2);
    check(rows).length.equals(3);
    check(merged.folder).equals(Folder.inbox);

    // A merged person leaves the inbox only once every room is archived.
    Folder folderOf({required bool voice, required bool chat}) => book
        .inbox("@me:x", [
          dm("!voice:x", "Robin", 10, "gvoice", [
            "tel:+13145550100",
          ], archived: voice),
          dm("!chat:x", "Robin", 20, "googlechat", [
            "tel:+13145550100",
          ], archived: chat),
        ])
        .single
        .folder;
    check(folderOf(voice: true, chat: false)).equals(Folder.inbox);
    check(folderOf(voice: true, chat: true)).equals(Folder.archive);
  });
  test("two rooms share one inbox row and timeline; a send uses only the selected room", () async {
    final s = MockLoom();
    final book = s.book;
    final p = book.contacts.firstWhere((p) => p.name == "Inés Park");
    final chat = p.routes.firstWhere((r) => r.network == Network.chat);
    final discord = p.routes.firstWhere((r) => r.network == Network.discord);
    final c = containerFor(s);
    final updated = Completer<void>();
    final inboxUpdated = Completer<void>();
    final merged = c.listen(mergedConversationProvider(s, p.id), (_, v) {
      if (!updated.isCompleted && v.value?.lastOrNull?.body == "Meet at ten.") {
        updated.complete();
      }
    });
    final inbox = c.listen(inboxRowsProvider(s), (_, v) {
      if (!inboxUpdated.isCompleted &&
          v.value?.firstOrNull?.latest.body == "Meet at ten.") {
        inboxUpdated.complete();
      }
    });
    await c.read(timelineProvider(s, discord.roomId).future);
    await c.read(timelineProvider(s, chat.roomId).future);
    await c.pump();
    final before = merged.read().requireValue;
    check(before.map((e) => e.roomId).toSet())
        .unorderedEquals({chat.roomId, discord.roomId});
    check(before.first.body)
        .equals("Did you see the listening room is open again?");
    check(before.last.body).equals("See you by the west doors.");
    check(await submitText(c, s, discord.roomId, "Meet at ten.")).isTrue();
    await Future.wait([updated.future, inboxUpdated.future]);
    final rows = inbox.read().requireValue;
    check(
      rows.where((r) => r.contact.id == p.id).single.latest.roomId,
    ).equals(discord.roomId);
    check(merged.read().requireValue.last.body).equals("Meet at ten.");
    check(
      (await s.timeline(roomId: chat.roomId).first).where(
        (e) => e.body == "Meet at ten.",
      ),
    ).isEmpty();
  });
  test(
    "replacement releases unopened views and isolates identical room IDs",
    () async {
      final old = MockLoom();
      final next = MockLoom();
      final c = containerFor(old);
      final room = old.book.contacts.first.routes.first.roomId;
      await old.sendText(roomId: room, body: "Only old account");
      final timeline = timelineProvider(old, room);
      final view = c.listen(timeline, (_, _) {});
      final inbox = c.listen(roomListProvider(old), (_, _) {});
      await c.read(roomListProvider(old).future);
      check((await c.read(timeline.future)).last.body)
          .equals("Only old account");
      view.close();
      inbox.close();
      await c.pump();
      c.read(accountProvider.notifier).replace(next);
      await c.pump();
      check(c.read(timeline.exists)).isFalse();
      await c.pump();
      check(c.read(roomListProvider(old).exists)).isFalse();
      check(c.read(syncStatusProvider(old).exists)).isFalse();
      c.listen(timelineProvider(next, room), (_, _) {});
      check(c.read(timelineProvider(next, room)).hasValue).isFalse();
      check(
        (await c.read(timelineProvider(next, room).future)).map((e) => e.body),
      ).not((it) => it.contains("Only old account"));
    },
  );
  test(
    "inbox, directory and revisited conversation share session subscriptions",
    () async {
      final s = _Counting();
      final c = containerFor(s);
      addTearDown(s.statuses.close);
      final offline = Completer<void>();
      final inbox = c.listen(inboxRowsProvider(s), (_, v) {
        if (v.hasError && !offline.isCompleted) offline.complete();
      });
      c.listen(contactsProvider(s), (_, _) {});
      check(s.lists).equals(0);
      s.statuses.add("error:offline");
      await offline.future;
      check(inbox.read().hasError).isTrue();
      s.statuses.add("running");
      await c.read(roomListProvider(s).future);
      final p = s.book.contacts.firstWhere((p) => p.id == "ines");
      final view = mergedConversationProvider(s, p.id);
      final first = c.listen(view, (_, _) {});
      for (final r in p.routes) {
        await c.read(timelineProvider(s, r.roomId).future);
      }
      first.close();
      await c.pump();
      c.listen(view, (_, _) {});
      s.statuses.add("error:offline");
      await c.pump();
      check(inbox.read().requireValue).isNotEmpty();
      s.statuses.add("running");
      await c.pump();
      check((s.starts, s.lists)).equals((1, 1));
      check(s.timelines).deepEquals({for (final r in p.routes) r.roomId: 1});
    },
  );
  test(
    "observing a failed command never replays it or fails another room",
    () async {
      final s = _Counting();
      final c = containerFor(s);
      final a = sendMessage((s, "a"));
      final b = sendMessage((s, "b"));
      final obs = c.listen(a, (_, _) {});
      final attempt = submitText(c, s, "a", "hello");
      check(c.read(a)).isA<MutationPending<void>>();
      check(c.read(b)).isA<MutationIdle<void>>();
      check(await submitText(c, s, "a", "duplicate")).isFalse();
      check(await attempt).isFalse();
      check(obs.read()).isA<MutationError<void>>();
      check(c.read(b)).isA<MutationIdle<void>>();
      obs.close();
      await c.pump();
      c.listen(a, (_, _) {});
      await c.pump();
      check(s.attempts).equals(1);
    },
  );
  test(
    "vector edits preserve unaffected rows and delete the replaced range",
    () async {
      final edits = Stream<ListEdit<int>>.fromIterable([
        (index: 0, remove: 0, insert: [1, 3, 4]),
        (index: 1, remove: 1, insert: [2, 3]),
        (index: 3, remove: 1, insert: []),
      ]);
      check(await applyEdits(edits).toList()).deepEquals([
        [1, 3, 4],
        [1, 2, 3, 4],
        [1, 2, 3],
      ]);
    },
  );
  test("preview code must match the active request", () async {
    final id = await beeperRequestCode(email: "avery@example.org");
    await check(
      beeperLogin(dataDir: "preview", request: id, code: "999999"),
    ).throws<FormatException>();
    final s = await beeperLogin(
      dataDir: "preview",
      request: id,
      code: "123456",
    );
    check(await restoreSession(dataDir: "preview")).identicalTo(s);
    await check(
      beeperLogin(dataDir: "preview", request: id, code: "123456"),
    ).throws<FormatException>();
  });
}

void ageTests() {
  final now = DateTime(2026, 12, 3, 9, 30);
  test(
    "relative labels pick the right text and shared tick at each boundary",
    () {
      (String, Tick?) at(Duration d) => ago(now.subtract(d), now, "en_US");
      check(at(const Duration(seconds: 5))).equals(("5s", Tick.second));
      check(at(const Duration(seconds: 29))).equals(("29s", Tick.second));
      check(at(const Duration(seconds: 37))).equals(("35s", Tick.fiveSeconds));
      check(at(const Duration(seconds: 60))).equals(("1m", Tick.minute));
      check(at(const Duration(minutes: 59, seconds: 59)))
          .equals(("59m", Tick.minute));
      check(at(const Duration(hours: 2)).$2).equals(Tick.day);
      // 00:10 yesterday is 33 h ago but still "Yesterday" by calendar day.
      check(ago(DateTime(2026, 12, 2, 0, 10), now, "en_US"))
          .equals(("Yesterday", Tick.day));
      check(ago(DateTime(2026, 11, 27, 23, 59), now, "en_US"))
          .equals(("Fri", Tick.day));
      check(ago(DateTime(2026, 11, 26, 12), now, "en_US"))
          .equals(("Nov 26", null));
      check(ago(DateTime(2025, 12, 25), now, "en_US"))
          .equals(("Dec 25, 2025", null));
    },
  );
  test("bridge bodies decode HTML entities once", () {
    check(plain("Janet &lt;j@x.com&gt; &amp; co"))
        .equals("Janet <j@x.com> & co");
    // A literal "&lt;" typed by someone arrives as "&amp;lt;" and must stay.
    check(plain("type &amp;lt; here")).equals("type &lt; here");
    check(plain("no entities")).equals("no entities");
  });
  test("day dividers go by calendar day: Today, weekday, then date", () {
    // 00:10 today is still Today; 23:59 yesterday is already a weekday.
    check(dayLabel(DateTime(2026, 12, 3, 0, 10), now, "en_US")).equals("Today");
    check(dayLabel(DateTime(2026, 12, 2, 23, 59), now, "en_US"))
        .equals("Wednesday");
    check(dayLabel(DateTime(2026, 11, 27, 9), now, "en_US")).equals("Friday");
    check(dayLabel(DateTime(2026, 11, 26, 23), now, "en_US")).equals("Nov 26");
    check(dayLabel(DateTime(2025, 12, 31), now, "en_US"))
        .equals("Dec 31, 2025");
  });

  testWidgets("four networks show two marks and +2, inside the avatar", (
    tester,
  ) async {
    final p = (
      id: "fan",
      name: "Fan Out",
      kind: Kind.chats,
      routes: [
        for (final (i, n) in [
          Network.matrix,
          Network.chat,
          Network.discord,
          Network.instagram,
        ].indexed)
          (roomId: "!$i:x", network: n, handle: "h$i"),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: Center(
            child: RepaintBoundary(
              key: const Key("badges"),
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 16,
                  children: [
                    Avatar(p, size: 40),
                    Avatar(p, size: 64),
                    Avatar((
                      id: "one",
                      name: "One Net",
                      kind: Kind.chats,
                      routes: [p.routes.first],
                    ), size: 40),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final fan = find.byType(Avatar).first;
    check(find.descendant(of: fan, matching: find.byType(Mark)))
        .findsExactly(2);
    check(find.descendant(of: fan, matching: find.text("+2"))).findsOne();
    for (final a in find.byType(Avatar).evaluate()) {
      final box = tester.getRect(find.byWidget(a.widget));
      final marks = find.descendant(
        of: find.byWidget(a.widget),
        matching: find.byType(Mark),
      );
      for (final m in marks.evaluate()) {
        final r = tester.getRect(find.byWidget(m.widget));
        check(r.right).isLessOrEqual(box.right);
        check(r.bottom).isLessOrEqual(box.bottom);
      }
    }
    await check(
      find.byKey(const Key("badges")),
    ).matchesGoldenFileStringPath("goldens/avatar_badges.png");
  });

  testWidgets("selection uses primary handles and wash (smartcopy2)", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(824, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: const Key("app"),
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: theme(night: true),
          home: SelectTextPage(
            body: "After dinner we walk to the Pageant, doors at 9.",
            sender: "Ava",
            time: DateTime(2026, 12, 3, 9, 38),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byType(TextField);
    await tester.longPressAt(tester.getTopLeft(field) + const Offset(30, 12));
    await tester.pumpAndSettle();
    final t = tester.widget<TextField>(field).controller!.selection;
    check(t.isCollapsed).isFalse();
    final scheme = theme(night: true).colorScheme;
    check(
      theme(night: true).textSelectionTheme.selectionHandleColor,
    ).equals(scheme.primary);
    await check(
      find.byKey(const Key("app")),
    ).matchesGoldenFileStringPath("goldens/selection_handles.png");
  });

  test("geo: URIs parse with accuracy and reject out-of-range points", () {
    check(parseGeo("geo:38.627,-90.199;u=35")).equals((
      lat: 38.627,
      lon: -90.199,
      accuracy: 35.0,
    ));
    check(parseGeo("GEO:-33.9,151.2,12")).equals((
      lat: -33.9,
      lon: 151.2,
      accuracy: null,
    ));
    check(parseGeo("geo:91,0")).isNull();
    check(parseGeo("geo:0,181")).isNull();
    check(parseGeo("https://example.org")).isNull();
    check(
      geoUri((lat: 38.6270004, lon: -90.199, accuracy: 34.6)),
    ).equals("geo:38.627000,-90.199000;u=35");
  });
}
