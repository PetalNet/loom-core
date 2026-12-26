import "dart:async";
import "dart:convert";
import "dart:io" show Platform;
import "dart:ui" as ui;

import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart" hide expect;
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/app/app.dart" show LoomApp;
import "package:loom_ui_shell/src/app/theme.dart";
import "package:loom_ui_shell/src/components/ago.dart";
import "package:loom_ui_shell/src/components/avatar.dart";
import "package:loom_ui_shell/src/components/empty_state.dart";
import "package:loom_ui_shell/src/components/network_mark.dart";
import "package:loom_ui_shell/src/components/photo.dart";
import "package:loom_ui_shell/src/features/composer/application/room_drafts.dart";
import "package:loom_ui_shell/src/features/composer/application/send.dart";
import "package:loom_ui_shell/src/features/composer/data/location.dart";
import "package:loom_ui_shell/src/features/conversation/application/timeline.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/message_parts.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/select_text.dart";
import "package:loom_ui_shell/src/features/inbox/application/inbox_rows.dart";
import "package:loom_ui_shell/src/features/inbox/data/room_list.dart";
import "package:loom_ui_shell/src/features/people/application/people.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/application/account.dart";
import "package:loom_ui_shell/src/features/session/application/sync.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/settings/application/control.dart";
import "package:loom_ui_shell/src/features/verification/presentation/onboarding.dart";
import "package:loom_ui_shell/src/shared/clock.dart";
import "package:loom_ui_shell/src/shared/storage.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

import "people_book.dart";

ProviderContainer containerFor(MockLoom session) =>
    ProviderContainer.test(overrides: [...previewOverrides(session)]);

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

/// A session whose chats can't be read while it is [down].
class _Unreachable extends _Counting {
  bool down = true;
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) {
    final Stream<List<TimelineEntry>> entries = super.timeline(roomId: roomId);
    return down ? Stream.error(StateError("offline")) : entries;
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

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawColor(Colors.teal, BlendMode.src);
  final ui.Image image = await recorder.endRecording().toImage(width, height);
  final ByteData? png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return png!.buffer.asUint8List();
}

class _Picture extends MockLoom {
  new(this.png);
  final Uint8List png;
  int fetches = 0;
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async {
    fetches++;
    return png;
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
  @override
  bool get receivesPushes => false;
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
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.value([
        for (var i = 0; i < 9; i++)
          TimelineEntry(
            id: "run$i",
            sender: userId(),
            body: "fixture $i",
            isOwn: true,
            kind: "text",
            ts: BigInt.from(
              DateTime(2026, 12, 3, 23, 59 + i).millisecondsSinceEpoch,
            ),
            delivery: i == 4 ? "failed" : "sent",
            edited: false,
            reactions: i == 2 || i == 5
                ? {
                    "love": ["@peer:example.org"],
                  }
                : {},
            myReactions: const [],
            reactionStates: const {},
            reactionBridge: const {},
            tapbacks: i == 5
                ? const {"love": Tapback(step: "failed", retry: true)}
                : {},
            readBy: const [],
            readReceipts: i == 2 || i == 7
                ? const [ReadReceipt(userId: "@theo:example.org")]
                : [],
          ),
      ]);
}

/// Theo's DM, where a bridge bot reads your message along with Theo.
class _BotReads extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.value([
        TimelineEntry(
          id: "mine",
          sender: userId(),
          body: "Wht???",
          isOwn: true,
          kind: "text",
          ts: BigInt.from(DateTime(2026, 12, 8, 22, 22).millisecondsSinceEpoch),
          delivery: "sent",
          edited: false,
          reactions: const {},
          myReactions: const [],
          reactionStates: const {},
          reactionBridge: const {},
          tapbacks: const {},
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
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.value([
        TimelineEntry(
          id: "mine",
          sender: userId(),
          body: "Who's in?",
          isOwn: true,
          kind: "text",
          ts: BigInt.from(DateTime(2026, 12, 9, 22).millisecondsSinceEpoch),
          delivery: "sent",
          edited: false,
          reactions: const {},
          myReactions: const [],
          reactionStates: const {},
          reactionBridge: const {},
          tapbacks: const {},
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

/// Theo's DM as a Beeper on-device Google Voice room: nothing on the server.
class _LocalChat extends _EmptyChat {
  @override
  Stream<List<RoomSummary>> rooms() {
    final String id = book.contacts
        .firstWhere((p) => p.id == "theo")
        .routes
        .first
        .roomId;
    return super.rooms().map(
      (all) => [
        for (final r in all)
          if (r.id != id)
            r
          else
            RoomSummary(
              id: r.id,
              name: r.name,
              encrypted: r.encrypted,
              unread: r.unread,
              lastRead: false,
              previewSettled: true,
              network: "gvoice",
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
              faces: const [],
              reactions: true,
              localBridge: true,
            ),
      ],
    );
  }
}

/// Theo's DM with a long history that new messages keep arriving in.
class _Growing extends MockLoom {
  final _more = StreamController<List<TimelineEntry>>.broadcast();
  List<TimelineEntry> _entries = [for (var i = 0; i < 60; i++) _entry(i)];

  static TimelineEntry _entry(int i) => TimelineEntry(
    id: "g$i",
    sender: i.isEven ? "@theo:example.org" : "@user:loom.test",
    senderName: "Theo",
    body: "growing $i",
    isOwn: i.isOdd,
    kind: "text",
    ts: BigInt.from(
      DateTime(2026, 12, 8, 20).millisecondsSinceEpoch + i * 60000,
    ),
    delivery: "sent",
    edited: false,
    reactions: const {},
    myReactions: const [],
    reactionStates: const {},
    reactionBridge: const {},
    tapbacks: const {},
    readBy: const [],
    readReceipts: const [],
  );

  void add(int n) {
    _entries = [
      ..._entries,
      for (var i = 0; i < n; i++) _entry(_entries.length + i),
    ];
    _more.add(_entries);
  }

  final typers = StreamController<List<Typer>>.broadcast();

  @override
  Stream<List<Typer>> typing({required String roomId}) => typers.stream;

  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.multi((sink) {
        sink.add(_entries);
        final StreamSubscription<List<TimelineEntry>> sub = _more.stream.listen(
          sink.add,
        );
        sink.onCancel = sub.cancel;
      });
}

class _PeerRun extends MockLoom {
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) =>
      Stream.value([
        for (final i in [1, 2])
          TimelineEntry(
            id: "peer$i",
            sender: "@peer:example.org",
            senderName: "Peer",
            senderAvatar: "grass",
            body: "bubble $i",
            isOwn: false,
            kind: "text",
            ts: BigInt.from(i * 1000),
            edited: false,
            reactions: const {},
            myReactions: const [],
            reactionStates: const {},
            reactionBridge: const {},
            tapbacks: const {},
            readBy: const [],
            readReceipts: const [],
          ),
      ]);
}

void main() {
  ageTests();
  testWidgets("DM rows omit identity; groups bookend the same sender run", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _PeerRun();
    for (final id in ["theo", "weekenders"]) {
      final Contact p = s.book.contacts.firstWhere((p) => p.id == id);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [...previewOverrides(s)],
          child: MaterialApp(
            home: Conversation(key: ValueKey(id), person: p),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder name = find.text("Peer");
      final Finder face = find.descendant(
        of: find.byType(CustomScrollView),
        matching: find.byType(MatrixPhoto),
      );
      check(find.text("bubble 1")).findsOne();
      check(find.text("bubble 2")).findsOne();
      if (id == "theo") {
        check(name).findsNothing();
        check(face).findsNothing();
      } else {
        check(name).findsOne();
        check(face).findsOne();
        check(tester.getBottomLeft(name).dy)
            .isLessThan(tester.getTopLeft(find.text("bubble 1")).dy);
        check(tester.getCenter(face).dy)
            .isGreaterThan(tester.getBottomLeft(find.text("bubble 1")).dy);
      }
    }
  });

  test("Beeper protocol aliases resolve to bundled network marks", () async {
    for (final (id, expected) in [
      ("gmessages-sms", Network.messages),
      ("gmessages-rcs", Network.messages),
      ("gvoice", Network.voice),
      ("instagramgo", Network.instagram),
      ("meta", Network.messenger),
      ("facebookgo", Network.messenger),
      ("sh-unknown", Network.bridge),
    ]) {
      check(networkOf(id)).equals(expected);
    }
    for (final Network n in Network.values) {
      check((await rootBundle.load("assets/badges/${n.badge}")).lengthInBytes)
          .isGreaterThan(0);
    }
  });
  testWidgets("verification belongs to this device, not the account", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    final first = _Device();
    final container = ProviderContainer.test(
      overrides: [
        accountProvider.overrideWithBuild((_, _) => first),
        deviceSettingsProvider.overrideWithValue(prefs),
      ],
    );
    Widget gate() => UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(home: VerifyGate(child: Text("inbox"))),
    );
    await tester.pumpWidget(gate());
    Future<void> show(_Device session) async {
      container.read(accountProvider.notifier).replace(session);
      await tester.pump();
      await tester.pump();
    }

    E2eeStatus status(String id, bool verified) => E2eeStatus(
      deviceId: id,
      recovery: "unknown",
      backup: "unknown",
      crossSigningComplete: verified,
      deviceVerified: verified,
      hasIdentity: true,
    );
    first.status.complete(status("first", true));
    await tester.pump();
    check(find.text("inbox")).findsOne();
    final second = _Device();
    await show(second);
    check(find.text("inbox")).findsNothing();
    second.status.complete(status("second", false));
    await tester.pump();
    check(find.text("Unlock your messages")).findsOne();
    await tester.ensureVisible(find.text("Skip for now"));
    await tester.pump();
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
    // Sign-in reads the status while it still says "Signing in…", so the
    // gate's first frame is the unlock step, not a splash.
    final signedIn = _Device()..status.complete(status("third", false));
    await VerifyGate.prepare(signedIn);
    await tester.pumpWidget(const SizedBox.shrink());
    container.read(accountProvider.notifier).replace(signedIn);
    await tester.pumpWidget(gate());
    check(find.text("Unlock your messages")).findsOne();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets("a reply to a photo quotes it with a real thumbnail", (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => MockLoom())],
        child: const MaterialApp(
          home: Scaffold(
            body: ReplyQuoteView(
              quote: ReplyQuote(
                eventId: r"$photo",
                sender: "@ava:example.org",
                senderName: "Ava",
                body: "Photo",
                media: MediaInfo(
                  source: "launch",
                  filename: "launch.jpg",
                  mimetype: "image/jpeg",
                ),
              ),
              name: "Ava",
              hue: Colors.blue,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    check(find.text("Photo")).findsOne();
    check(
      find.descendant(
        of: find.byType(QuoteThumb),
        matching: find.byType(Image),
      ),
    ).findsOne();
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
    check(
      QuoteThumb.label(
        MediaInfo(
          source: "s",
          filename: "voice.m4a",
          mimetype: "audio/mp4",
          durationMs: BigInt.from(3000),
        ),
      ),
    ).equals("Voice message");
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
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => MockLoom())],
        child: MaterialApp(
          home: Center(
            child: SizedBox(
              width: 160,
              child: MediaView(media: video, onOpen: () => opened = true),
            ),
          ),
        ),
      ),
    );
    check(tester.getSize(find.byType(MediaView))).equals(const Size(160, 120));
    await tester.tap(find.byIcon(Symbols.play_arrow_rounded));
    check(opened).isTrue();
  });
  testWidgets("a photo's tile takes the shape of the photo itself", (
    tester,
  ) async {
    // The test view is 800 wide, so a tile is at most 360 by 360.
    for (final (name, pixels, claimed, tile) in [
      ("no size, as from iMessage", (90, 200), null, const Size(162, 360)),
      ("a wrong size", (200, 100), (300, 400), const Size(360, 180)),
      ("too tall to tap uncropped", (20, 200), null, const Size(120, 360)),
    ]) {
      final s = _Picture(
        (await tester.runAsync(() => _png(pixels.$1, pixels.$2)))!,
      );
      Widget app({required bool shown}) => ProviderScope(
        key: ValueKey(name),
        overrides: previewOverrides(s),
        child: MaterialApp(
          home: Center(
            child: shown
                ? MediaView(
                    media: MediaInfo(
                      source: name,
                      filename: "photo.png",
                      mimetype: "image/png",
                      width: claimed?.$1,
                      height: claimed?.$2,
                    ),
                  )
                : null,
          ),
        ),
      );
      Size size() => tester.getSize(find.byType(MediaView));
      await tester.pumpWidget(app(shown: true));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      check(because: name, size()).equals(tile);

      // Scrolled away until its bytes are gone, then back: the placeholder
      // has the photo's shape, so the chat does not jump.
      await tester.pumpWidget(app(shown: false));
      await tester.pump(const Duration(minutes: 1));
      await tester.pumpWidget(app(shown: true));
      check(because: name, find.byType(Image)).findsNothing();
      check(because: name, size()).equals(tile);
      await tester.pump();
      check(because: name, s.fetches).equals(2);
    }
  });
  testWidgets(
    "a photo whose download fails retries without reopening the chat",
    (tester) async {
      final s = _LateMedia();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [accountProvider.overrideWithBuild((_, _) => s)],
          child: const MaterialApp(
            home: MediaView(
              media: MediaInfo(
                source: "photo",
                filename: "photo.png",
                mimetype: "image/png",
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      check(find.byIcon(Symbols.broken_image_rounded)).findsOne();
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      check(s.fetches).equals(2);
      check(find.byIcon(Symbols.broken_image_rounded)).findsNothing();
      check(find.byType(Image)).findsOne();
    },
  );
  testWidgets("only a Matrix DM omits the header network badge", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = MockLoom();
    for (final id in ["weekenders", "theo"]) {
      final Contact person = s.book.contacts.firstWhere((p) => p.id == id);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [...previewOverrides(s)],
          child: MaterialApp(
            home: Conversation(key: ValueKey(id), person: person),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder header = find.descendant(
        of: find.byType(AppBar),
        matching: find.byType(Avatar),
      );
      final Finder badge = find.descendant(
        of: header,
        matching: find.byType(Mark),
      );
      check(badge.evaluate().length).equals(id == "weekenders" ? 1 : 0);
    }
  });
  testWidgets("bubbles tuck only across adjacent edges in a run", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 1100);
    addTearDown(tester.view.reset);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _RunTimeline();
    final Contact dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: dm)),
      ),
    );
    await tester.pumpAndSettle();
    // Midnight before 1, reactions under 2 and 5, failed send at 4,
    // failed reaction under 5, visible DM receipt under 7 (not 2).
    BorderRadius corners(int i) {
      final ClipRRect clip = tester.widget<ClipRRect>(
        find
            .ancestor(
              of: find.text("fixture $i"),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      return clip.borderRadius.resolve(TextDirection.ltr);
    }

    check(find.text("Retry")).findsOne();
    check(find.textContaining("Seen by ")).findsOne();
    for (var i = 0; i < 9; i++) {
      final BorderRadius radius = corners(i);
      check(radius.topRight.x).equals(i == 2 || i == 7 ? 6 : 20);
      check(radius.bottomRight.x).equals(i == 1 || i == 6 ? 6 : 20);
    }
    // A tap opens nothing under a bubble (#400), so the flush 1–2 pair
    // stays flush.
    await tester.tap(find.text("fixture 1"));
    await tester.pumpAndSettle();
    check(corners(1).bottomRight.x).equals(6);
    check(corners(2).topRight.x).equals(6);
  });
  // Eli 12-08: "Seen by Theo Ellis and Theo Ellis". A DM named
  // every reader it had no member name for after the person.
  testWidgets("a DM's Seen by names only its people", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _BotReads();
    final Contact dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: dm)),
      ),
    );
    await tester.pumpAndSettle();
    check(find.text("Seen by ${dm.name}")).findsOne();
  });
  // #291: a reader first shows by their ID, then by name once the room's
  // members load. The old row cache kept the ID-named row.
  testWidgets("Seen by names update once the members load", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _LateMembers();
    final Contact studio = s.book.contacts.firstWhere((p) => p.id == "studio");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: studio)),
      ),
    );
    await tester.pumpAndSettle();
    check(find.text("Seen by ava")).findsOne();
    s.members.complete(const [
      Typer(userId: "@ava:example.org", name: "Ava Stone"),
    ]);
    await tester.pumpAndSettle();
    check(find.text("Seen by Ava Stone")).findsOne();
  });
  // #330: a chat with nothing in it says so instead of looking blank.
  testWidgets("an empty chat says no messages yet", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _EmptyChat();
    final Contact dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: dm)),
      ),
    );
    await tester.pumpAndSettle();
    check(find.text("No messages yet")).findsOne();
  });
  // #146: an on-device bridge's room is not an empty chat; it says where the
  // messages are, with the network's name and logo.
  testWidgets("a local bridge chat says its messages are elsewhere", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _LocalChat();
    final Contact dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: dm)),
      ),
    );
    await tester.pumpAndSettle();
    check(find.text("No messages yet")).findsNothing();
    final Finder state = find.byType(EmptyState);
    check(
      find.descendant(
        of: state,
        matching: find.text("Google Voice messages are on another device"),
      ),
    ).findsOne();
    check(
      find.descendant(of: state, matching: find.textContaining("local bridge")),
    ).findsOne();
    check(
      tester
          .widget<Mark>(find.descendant(of: state, matching: find.byType(Mark)))
          .net,
    ).equals(Network.voice);
    // Nothing sent from here would reach the device that runs the bridge.
    check(find.byType(TextField)).findsNothing();
  });
  // Eli 12-08: most of Homelab showed "Couldn't show this message". Rows
  // that arrived after the chat opened were cached with the newer-rows
  // sliver's context; someone starting to type inserts the typing sliver
  // ahead of it, which replaces that sliver, and a cached row built again
  // later looked up through the old, unmounted one.
  testWidgets("new rows still draw when someone starts typing", (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final s = _Growing();
    final Contact dm = s.book.contacts.firstWhere((p) => p.id == "theo");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(home: Conversation(person: dm)),
      ),
    );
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
    final Finder list = find.byType(Scrollable).first;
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
    "last chat clears the floating bar; Low and Archive are views of Chats",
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
      final Finder scroll = find.byType(CustomScrollView);
      await tester.fling(scroll, const Offset(0, -1300), 2400);
      await tester.pumpAndSettle();
      final ui.Rect last = tester.getRect(
        find.widgetWithText(InkWell, "Ruth Finn").first,
      );
      final ui.Rect fab = tester.getRect(find.byType(FloatingActionButton));
      check(last.bottom).isLessOrEqual(fab.top);
      check(find.text("Low priority")).findsNothing();
      // The switcher stays at the top of a list scrolled to its end.
      await tester.tap(find.byTooltip("Change view"));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Low priority"));
      await tester.pumpAndSettle();
      check(find.text("Rowan Chen")).findsOne();
      await tester.tap(find.byTooltip("Change view"));
      await tester.pumpAndSettle();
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
      final SharedPreferences store = await SharedPreferences.getInstance();
      final s = MockLoom();
      ProviderContainer open() => ProviderContainer.test(
        overrides: [
          deviceSettingsProvider.overrideWithValue(store),
          ...previewOverrides(s),
        ],
      );
      final ProviderContainer c = open();
      final ProviderSubscription<AsyncValue<IList<ThreadRow>>> all = c.listen(
        inboxRowsProvider(s, all: true),
        (_, _) {},
      );
      final ProviderSubscription<AsyncValue<IList<ThreadRow>>> chats = c.listen(
        inboxRowsProvider(s),
        (_, _) {},
      );
      await c.read(roomListProvider(s).future);
      final Control controls = c.read(controlProvider(s));
      final List<Endpoint> chatsOnGoogle = s.book.contacts
          .expand((c) => c.routes)
          .where((r) => r.network == Network.chat)
          .toList();
      for (final route in chatsOnGoogle) {
        await controls.set("inAll", false, scope: roomScope(route.roomId));
      }
      check(all.read().requireValue.map((r) => r.contact.id))
          .not((it) => it.contains("june"));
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
        open()
            .read(controlProvider(s))
            .value("inAll", true, scope: roomScope(chatsOnGoogle.first.roomId)),
      ).isFalse();
    },
  );
  testWidgets(
    "in Split mode reopening a room restores only its own unsent draft",
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final SharedPreferences store = await SharedPreferences.getInstance();
      final session = MockLoom();
      await Control(session.userId(), store).set("combined", false);
      final Contact p = session.book.contacts.firstWhere((p) => p.id == "ines");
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
                person: p,
                initialRoom: room,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      final Finder field = find.byType(TextField);
      await open(p.routes.first.roomId);
      await tester.enterText(field, "Unsent on first route");
      await open(p.routes.last.roomId);
      check(tester.widget<TextField>(field).controller!.text).equals("");
      await open(p.routes.first.roomId);
      check(tester.widget<TextField>(field).controller!.text)
          .equals("Unsent on first route");
    },
  );
  testWidgets("a reply draft from an earlier session reaches its original", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final SharedPreferences store = await SharedPreferences.getInstance();
    final session = _Replies();
    final Contact p = session.book.contacts.firstWhere((p) => p.id == "theo");
    final String room = p.routes.single.roomId;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    // Item IDs only hold for one timeline session; the event ID does not change.
    RoomDrafts(store, session.userId()).write(
      room,
      "On it",
      Event(
        roomId: room,
        id: "item-from-last-session",
        eventId: r"$photo",
        body: "Photo",
        time: DateTime(2026, 12, 6),
        delivery: Delivery.received,
        reactions: {},
        readers: [],
        myReactions: {},
        tapbacks: {},
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          deviceSettingsProvider.overrideWithValue(store),
          ...previewOverrides(session),
        ],
        child: MaterialApp(
          home: Conversation(person: p, initialRoom: room),
        ),
      ),
    );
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
    final SharedPreferences store = await SharedPreferences.getInstance();
    final ({Event? reply, String text}) draft = RoomDrafts(
      store,
      "@me:x",
    ).read("!room:x");
    check(draft.text).equals("On it");
    check(draft.reply).isNull();
  });
  testWidgets("completing a shortcode preserves text after the cursor", (
    tester,
  ) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = MockLoom();
    final Contact person = session.book.contacts.firstWhere(
      (p) => p.id == "theo",
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: MaterialApp(
          home: Conversation(
            person: person,
            initialRoom: person.routes.single.roomId,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder field = find.byType(TextField);
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: "Hi :thumbsup everyone",
        selection: TextSelection.collapsed(offset: 12),
      ),
    );
    await tester.pump();
    await tester.tap(find.text("👍 :thumbsup:"));
    await tester.pumpAndSettle();
    final TextEditingValue value = tester
        .widget<TextField>(field)
        .controller!
        .value;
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
    final Contact p = s.book.contacts.firstWhere((p) => p.id == "ines");
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(s)],
        child: MaterialApp(
          home: Conversation(
            person: p,
            initialRoom: p.routes
                .firstWhere((r) => r.network == Network.chat)
                .roomId,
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
    check(tester.widget<TextField>(find.byType(TextField)).controller!.text)
        .equals("Same text");
  });
  test(
    "without identity metadata, equal display names stay separate",
    () async {
      final s = _SameNames();
      final List<ThreadRow> rows = inboxOf(s.userId(), await s.rooms().first);
      check(rows.map((r) => r.contact.routes.single.roomId))
          .unorderedEquals(["!one:x", "!two:x"]);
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
    final List<ThreadRow> rows = inboxOf("@me:x", [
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
    final ThreadRow merged = rows.singleWhere(
      (r) => r.contact.routes.length > 1,
    );
    check(
      merged.contact.routes.map((r) => (r.roomId, r.network)),
    ).unorderedEquals([("!voice:x", Network.voice), ("!chat:x", Network.chat)]);
    // The core ranked Voice first even though Chat's clock is later.
    check(merged.contact.name).equals("Robin");
    check(rows.first.latest.roomId).equals("!voice:x");
    check(rows.first.latest.time.millisecondsSinceEpoch).equals(10);
    check(merged.unread).equals(2);
    check(rows).length.equals(3);
    check(merged.folder).equals(Folder.inbox);

    // A merged person leaves the inbox only once every room is archived.
    Folder folderOf({required bool voice, required bool chat}) =>
        inboxOf("@me:x", [
          dm("!voice:x", "Robin", 10, "gvoice", [
            "tel:+13145550100",
          ], archived: voice),
          dm("!chat:x", "Robin", 20, "googlechat", [
            "tel:+13145550100",
          ], archived: chat),
        ]).single.folder;
    check(folderOf(voice: true, chat: false)).equals(Folder.inbox);
    check(folderOf(voice: true, chat: true)).equals(Folder.archive);
  });
  test("two rooms share one inbox row and timeline; a send uses only the selected room", () async {
    final s = MockLoom();
    final Contact p = s.book.contacts.firstWhere((p) => p.name == "Inés Park");
    final Endpoint chat = p.routes.firstWhere((r) => r.network == Network.chat);
    final Endpoint discord = p.routes.firstWhere(
      (r) => r.network == Network.discord,
    );
    final ProviderContainer c = containerFor(s);
    final updated = Completer<void>();
    final inboxUpdated = Completer<void>();
    final ProviderSubscription<AsyncValue<IList<Event>>> merged = c.listen(
      mergedConversationProvider(s, p.id),
      (_, v) {
        if (!updated.isCompleted &&
            v.value?.lastOrNull?.body == "Meet at ten.") {
          updated.complete();
        }
      },
    );
    final ProviderSubscription<AsyncValue<IList<ThreadRow>>> inbox = c.listen(
      inboxRowsProvider(s),
      (_, v) {
        if (!inboxUpdated.isCompleted &&
            v.value?.firstOrNull?.latest.body == "Meet at ten.") {
          inboxUpdated.complete();
        }
      },
    );
    await c.read(timelineProvider(s, discord.roomId).future);
    await c.read(timelineProvider(s, chat.roomId).future);
    await c.pump();
    final IList<Event> before = merged.read().requireValue;
    check(before.map((e) => e.roomId).toSet())
        .unorderedEquals({chat.roomId, discord.roomId});
    check(before.first.body)
        .equals("Did you see the listening room is open again?");
    check(before.last.body).equals("See you by the west doors.");
    check(await submitText(c, s, discord.roomId, "Meet at ten.")).isTrue();
    await Future.wait([updated.future, inboxUpdated.future]);
    final IList<ThreadRow> rows = inbox.read().requireValue;
    check(rows.where((r) => r.contact.id == p.id).single.latest.roomId)
        .equals(discord.roomId);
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
      final ProviderContainer c = containerFor(old);
      final String room = old.book.contacts.first.routes.first.roomId;
      await old.sendText(roomId: room, body: "Only old account");
      final TimelineProvider timeline = timelineProvider(old, room);
      final ProviderSubscription<AsyncValue<IList<Event>>> view = c.listen(
        timeline,
        (_, _) {},
      );
      final ProviderSubscription<AsyncValue<IList<RoomSummary>>> inbox = c
          .listen(roomListProvider(old), (_, _) {});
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
      final ProviderContainer c = containerFor(s);
      addTearDown(s.statuses.close);
      final offline = Completer<void>();
      final ProviderSubscription<AsyncValue<IList<ThreadRow>>> inbox = c.listen(
        inboxRowsProvider(s),
        (_, v) {
          if (v.hasError && !offline.isCompleted) offline.complete();
        },
      );
      final ProviderSubscription<AsyncValue<IList<Contact>>> people = c.listen(
        contactsProvider(s),
        (_, _) {},
      );
      check(people.read().isLoading).isTrue();
      final ProviderSubscription<AsyncValue<IList<Event>>> early = c.listen(
        mergedConversationProvider(s, "ines"),
        (_, _) {},
      );
      check(early.read().hasValue).isFalse();
      early.close();
      check(s.lists).equals(0);
      s.statuses.add("error:offline");
      await offline.future;
      check(inbox.read().hasError).isTrue();
      check(people.read().hasError).isTrue();
      s.statuses.add("running");
      await c.read(roomListProvider(s).future);
      final Contact p = s.book.contacts.firstWhere((p) => p.id == "ines");
      final MergedConversationProvider view = mergedConversationProvider(
        s,
        p.id,
      );
      final ProviderSubscription<AsyncValue<IList<Event>>> first = c.listen(
        view,
        (_, _) {},
      );
      for (final Endpoint r in p.routes) {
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
  test("a chat that failed to load is read again on reconnecting", () async {
    final s = _Unreachable();
    addTearDown(s.statuses.close);
    final ProviderContainer c = containerFor(s);
    final String room = s.book.contacts
        .firstWhere((p) => p.id == "ines")
        .routes
        .first
        .roomId;
    final ProviderSubscription<AsyncValue<IList<Event>>> chat = c.listen(
      timelineProvider(s, room),
      (_, _) {},
    );
    Future<void> status(String value) async {
      s.statuses.add(value);
      await pumpEventQueue();
    }

    await status("error:offline");
    check(chat.read().hasError).isTrue();
    // Still offline: nothing is asked again.
    await status("error:still offline");
    check(s.timelines[room]).equals(1);

    s.down = false;
    await status("synced");
    check(chat.read().hasError).isFalse();
    check(chat.read().requireValue).isNotEmpty();
    check(s.timelines[room]).equals(2);

    // A chat that loaded is not read again.
    await status("error:offline");
    await status("synced");
    check(s.timelines[room]).equals(2);
  });
  testWidgets("a chat that failed while connected can be tried again", (
    t,
  ) async {
    final s = _Unreachable();
    addTearDown(s.statuses.close);
    final Contact p = s.book.contacts.firstWhere((p) => p.id == "ines");
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: previewOverrides(s),
        child: MaterialApp(home: Conversation(person: p)),
      ),
    );
    // The connection's own notices never settle.
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await t.pump(const Duration(milliseconds: 100));
      }
    }

    s.statuses.add("synced");
    await settle();
    check(find.text("Can't load this chat").evaluate()).length.equals(1);

    s.down = false;
    await t.tap(find.text("Try again"));
    await settle();
    check(find.text("Can't load this chat").evaluate()).isEmpty();
    for (final Endpoint r in p.routes) {
      check(s.timelines[r.roomId]).equals(2);
    }
  });
  test(
    "observing a failed command never replays it or fails another room",
    () async {
      final s = _Counting();
      final ProviderContainer c = containerFor(s);
      final Mutation<void> a = sendMessage((s, "a"));
      final Mutation<void> b = sendMessage((s, "b"));
      final ProviderSubscription<MutationState<void>> obs = c.listen(
        a,
        (_, _) {},
      );
      final Future<bool> attempt = submitText(c, s, "a", "hello");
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
  test("preview code must match the active request", () async {
    final signIn = MockSignIn();
    final String id = await signIn.requestCode("avery@example.org");
    await check(signIn.code(request: id, code: "999999"))
        .throws<FormatException>();
    check(await signIn.code(request: id, code: "123456")).isA<MockLoom>();
    await check(signIn.code(request: id, code: "123456"))
        .throws<FormatException>();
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
    check(plain("Noor &lt;n@x.com&gt; &amp; co")).equals("Noor <n@x.com> & co");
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
    final p = Contact(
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
          Endpoint(roomId: "!$i:x", network: n, handle: "h$i"),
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
                    Avatar(
                      Contact(
                        id: "one",
                        name: "One Net",
                        kind: Kind.chats,
                        routes: [p.routes.first],
                      ),
                      size: 40,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Finder fan = find.byType(Avatar).first;
    check(find.descendant(of: fan, matching: find.byType(Mark)))
        .findsExactly(2);
    check(find.descendant(of: fan, matching: find.text("+2"))).findsOne();
    for (final Element a in find.byType(Avatar).evaluate()) {
      final ui.Rect box = tester.getRect(find.byWidget(a.widget));
      final Finder marks = find.descendant(
        of: find.byWidget(a.widget),
        matching: find.byType(Mark),
      );
      for (final Element m in marks.evaluate()) {
        final ui.Rect r = tester.getRect(find.byWidget(m.widget));
        check(r.right).isLessOrEqual(box.right);
        check(r.bottom).isLessOrEqual(box.bottom);
      }
    }
    await check(find.byKey(const Key("badges"))).matchesGoldenFileStringPath(
      Platform.isMacOS
          ? "goldens/avatar_badges_macos.png"
          : "goldens/avatar_badges.png",
    );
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
    final Finder field = find.byType(TextField);
    await tester.longPressAt(tester.getTopLeft(field) + const Offset(30, 12));
    await tester.pumpAndSettle();
    final TextSelection t = tester
        .widget<TextField>(field)
        .controller!
        .selection;
    check(t.isCollapsed).isFalse();
    final ColorScheme scheme = theme(night: true).colorScheme;
    check(theme(night: true).textSelectionTheme.selectionHandleColor)
        .equals(scheme.primary);
    await check(find.byKey(const Key("app"))).matchesGoldenFileStringPath(
      Platform.isMacOS
          ? "goldens/selection_handles_macos.png"
          : "goldens/selection_handles.png",
    );
  });

  test("geo: URIs parse with accuracy and reject out-of-range points", () {
    check(parseGeo("geo:38.627,-90.199;u=35"))
        .equals((lat: 38.627, lon: -90.199, accuracy: 35.0));
    check(parseGeo("GEO:-33.9,151.2,12"))
        .equals((lat: -33.9, lon: 151.2, accuracy: null));
    check(parseGeo("geo:91,0")).isNull();
    check(parseGeo("geo:0,181")).isNull();
    check(parseGeo("https://example.org")).isNull();
    check(geoUri((lat: 38.6270004, lon: -90.199, accuracy: 34.6)))
        .equals("geo:38.627000,-90.199000;u=35");
  });
}
