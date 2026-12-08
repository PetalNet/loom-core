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
  );

  // #100: a merged person's rooms interleave by time without a full sort.
  test("a person's rooms merge oldest first, earlier rooms first on a tie", () {
    final merged = byTime([
      [e("a", "a1", 1), e("a", "a3", 3), e("a", "a5", 5)],
      [e("b", "b2", 2), e("b", "b3", 3), e("b", "b6", 6)],
    ]);
    expect(merged.map((m) => m.id), ["a1", "b2", "a3", "b3", "a5", "b6"]);
  });

  test("a room that arrives out of time order is still ordered", () {
    final merged = byTime([
      [e("a", "a4", 4), e("a", "a1", 1), e("a", "a1b", 1)],
      [e("b", "b2", 2)],
    ]);
    expect(merged.map((m) => m.id), ["a1", "a1b", "b2", "a4"]);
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
    expect(identical(second[0], first[0]), isTrue);
    expect(second[1].reactions, {
      "👍": ["@b:x"],
    });
    expect(second[2].readers.single.userId, "@b:x");
    // The next snapshot compares against the changed entries, not the first.
    final third = events([entry("1"), entry("2"), entry("3")]);
    expect(third[1].reactions, isEmpty);
    expect(third[2].readers, isEmpty);
  });
}
