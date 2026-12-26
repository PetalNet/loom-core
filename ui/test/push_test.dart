import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_spike/src/rust/api/loom.dart" as rust;
import "package:loom_ui_shell/src/features/inbox/data/room_list.dart";
import "package:loom_ui_shell/src/features/people/application/people.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/push/application/push.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";

void main() {
  test("tray IDs are deterministic across processes and releases", () {
    check(notificationId("!dm:beeper.local")).equals(88550622);
  });

  Stacked m(int ts, {String sender = "@emre:x"}) => (
    sender: sender,
    senderId: sender,
    avatar: null,
    text: "m$ts",
    ts: ts,
    image: null,
  );

  // #123: later messages stack into the room's notification, newest last.
  test("a room's notification keeps its newest messages in order", () {
    var shown = <Stacked>[];
    for (var ts = 1; ts <= stackLimit + 2; ts++) {
      shown = stack(shown, m(ts));
    }
    check(shown.map((s) => s.ts))
        .deepEquals([for (var ts = 3; ts <= stackLimit + 2; ts++) ts]);
  });

  test("a redelivered push does not repeat its message", () {
    final List<Stacked> once = stack([m(1), m(2, sender: "@petra:x")], m(2));
    check(once.map((s) => (s.ts, s.senderId)))
        .deepEquals([(1, "@emre:x"), (2, "@petra:x"), (2, "@emre:x")]);
    check(stack(once, m(2)).length).equals(3);
  });

  // Eli got Loom notifications twice: an old endpoint's pusher, or a
  // redelivery, pushes the same event again.
  test("an event already notified is not notified again", () {
    final List<String> seen = notified([], r"$a")!;
    check(notified(seen, r"$a")).isNull();
    check(notified(seen, r"$b")).isNotNull().deepEquals([r"$a", r"$b"]);
    var many = <String>[];
    for (var i = 0; i < 60; i++) {
      many = notified(many, "\$$i")!;
    }
    check(many.length).equals(50);
    check(many.last).equals(r"$59");
    check(notified(many, r"$59")).isNull();
  });

  // A bridged DM outside m.direct, with the bridge bot and a puppet as
  // members: the SDK names it "petra and 2 others" and doesn't call it
  // direct, while the inbox lists it as Petra (Eli 12-08).
  test("a notification takes the inbox's name for a bridged DM", () async {
    const id = "!dm:beeper.local";
    final session = _BridgedDm();
    final c = ProviderContainer.test(overrides: [...previewOverrides(session)]);
    final ProviderSubscription<AsyncValue<IList<rust.RoomSummary>>> rooms = c
        .listen(roomListProvider(session), (_, _) {});
    await c.read(roomListProvider(session).future);
    final String? name = c.read(roomNameProvider(session, id));
    check(name).equals("Petra");
    final m = rust.PushPreview_Message(
      room: "petra and 2 others",
      sender: "Petra",
      senderId: "@petra:beeper.local",
      body: "hi",
      isDirect: false,
      ts: BigInt.one,
    );
    check(noticeText(m, room: name, direct: true)).equals(("Petra", "hi"));
    // Headless pushes have no room list and keep the core's guess.
    check(noticeText(m)).equals(("petra and 2 others", "Petra: hi"));
    rooms.close();
  });
}

class _BridgedDm extends MockLoom {
  @override
  String? get addressBook => null;

  @override
  Stream<List<RoomSummary>> rooms() => Stream.value([
    RoomSummary(
      faces: const [],
      reactions: true,
      id: "!dm:beeper.local",
      name: "Petra",
      unread: BigInt.zero,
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
