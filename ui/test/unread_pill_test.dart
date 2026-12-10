import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/loom.dart";

void main() {
  Event e(String id, Delivery delivery) => (
    id: id,
    roomId: "!r:x",
    body: id,
    time: DateTime.utc(2026, 12, 8),
    delivery: delivery,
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

  // #28: the SDK counts only others' messages, so your own replies and room
  // events after them don't move the first unread.
  test("the first unread counts back over others' messages only", () {
    final list = [
      e("old", Delivery.received),
      e("u1", Delivery.received),
      e("mine", Delivery.read),
      e("u2", Delivery.received),
      e("joined", Delivery.system),
      e("u3", Delivery.received),
      e("mine2", Delivery.sent),
    ];
    check(list[firstUnreadIndex(list, 3)!].id).equals("u1");
    check(list[firstUnreadIndex(list, 1)!].id).equals("u3");
    check(firstUnreadIndex(list, 0)).isNull();
    // More unread than loaded: not reachable yet.
    check(firstUnreadIndex(list, 5)).isNull();
  });
}
