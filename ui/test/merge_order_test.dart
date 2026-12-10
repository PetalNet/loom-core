import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/loom.dart";

void main() {
  Event e(String room, String id, int minute) => (
    id: id,
    roomId: room,
    body: id,
    time: DateTime.utc(2026, 12, 6, 0, minute),
    delivery: Delivery.received,
    readAt: null,
    reactions: const {},
    media: null,
    reply: null,
    readers: const [],
    rejected: null,
    myReactions: const {},
    tapbacks: const {},
    eventId: null,
    geo: null,
    html: null,
    sender: null,
    senderName: null,
    senderAvatar: null,
    kind: "text",
    edited: false,
  );

  // Eli 12-08: one reader counts once under a message, with their newest
  // read, however many receipts of theirs land before your next message.
  test("a reader with several receipts is seen once, at their newest", () {
    Event at(String id, Delivery d, List<ReadReceipt> readers) => (
      id: id,
      roomId: "dm",
      body: id,
      time: DateTime.utc(2026, 12, 8),
      delivery: d,
      readAt: null,
      reactions: const {},
      media: null,
      reply: null,
      readers: readers,
      rejected: null,
      myReactions: const {},
      tapbacks: const {},
      eventId: null,
      geo: null,
      html: null,
      sender: null,
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
    );
    final unthreaded = ReadReceipt(userId: "@parker:x", ts: BigInt.from(1));
    final main = ReadReceipt(userId: "@parker:x", ts: BigInt.from(2));
    final seen = seenAt([
      at("photo", Delivery.sent, const []),
      at("p1", Delivery.received, [unthreaded, main]),
      at("p2", Delivery.received, [main]),
      at("wht", Delivery.sent, const []),
    ]);
    check(seen.keys).deepEquals([("dm", "photo")]);
    check(seen[("dm", "photo")]!).deepEquals([main]);
  });

  // #100: a merged person's rooms interleave by time without a full sort.
  test("a person's rooms merge oldest first, earlier rooms first on a tie", () {
    final merged = byTime([
      [e("a", "a1", 1), e("a", "a3", 3), e("a", "a5", 5)],
      [e("b", "b2", 2), e("b", "b3", 3), e("b", "b6", 6)],
    ]);
    check(merged.map((m) => m.id))
        .deepEquals(["a1", "b2", "a3", "b3", "a5", "b6"]);
  });

  test("a room that arrives out of time order is still ordered", () {
    final merged = byTime([
      [e("a", "a4", 4), e("a", "a1", 1), e("a", "a1b", 1)],
      [e("b", "b2", 2)],
    ]);
    check(merged.map((m) => m.id)).deepEquals(["a1", "a1b", "b2", "a4"]);
  });

  // #100: each snapshot arrives as new objects; only what changed is new.
  test("a new snapshot keeps unchanged events and renews changed ones", () {
    TimelineEntry entry(
      String id, {
      Map<String, List<String>>? reactions,
      List<ReadReceipt>? receipts,
    }) => TimelineEntry(
      id: id,
      sender: "@a:x",
      body: "hi $id",
      ts: BigInt.from(1),
      isOwn: true,
      kind: "text",
      edited: false,
      reactions: reactions ?? {},
      myReactions: [],
      reactionStates: {},
      reactionBridge: {},
      tapbacks: {},
      readBy: [],
      readReceipts: receipts ?? [],
    );
    final events = RoomEvents("@me:x", "!r");
    final first = events([entry("1"), entry("2"), entry("3")]);
    final second = events([
      entry("1"),
      entry(
        "2",
        reactions: {
          "👍": ["@b:x"],
        },
      ),
      entry(
        "3",
        receipts: [ReadReceipt(userId: "@b:x", ts: BigInt.two)],
      ),
    ]);
    check(identical(second[0], first[0])).isTrue();
    check(second[1].reactions).deepEquals({
      "👍": ["@b:x"],
    });
    check(second[2].readers.single.userId).equals("@b:x");
    // The next snapshot compares against the changed entries, not the first.
    final third = events([entry("1"), entry("2"), entry("3")]);
    check(third[1].reactions).isEmpty();
    check(third[2].readers).isEmpty();
  });

  // #233, #234: the core's kind and edited flag reach the event, and an
  // edit arriving later replaces the event the last snapshot built.
  test("an emote keeps its kind, and an edit marks it edited", () {
    TimelineEntry emote({required bool edited}) => TimelineEntry(
      id: "1",
      sender: "@b:x",
      body: "waves",
      ts: BigInt.from(1),
      isOwn: false,
      kind: "emote",
      edited: edited,
      reactions: {},
      myReactions: [],
      reactionStates: {},
      reactionBridge: {},
      tapbacks: {},
      readBy: [],
      readReceipts: [],
    );
    final events = RoomEvents("@me:x", "!r");
    final before = events([emote(edited: false)]).single;
    check(before.kind).equals("emote");
    check(before.edited).isFalse();
    check(events([emote(edited: true)]).single.edited).isTrue();
  });
}
