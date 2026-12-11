import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  // Rows marked "own" are yours, on the far side from the gutter.
  List<ReplyLine> lines(List<int?> targets, {Set<int> own = const {}}) =>
      nearbyReplyLines([
        for (final (i, target) in targets.indexed)
          (
            roomId: "room",
            id: "$i",
            eventId: "$i",
            body: "",
            time: DateTime(2026),
            delivery: own.contains(i) ? Delivery.sent : Delivery.received,
            readAt: null,
            reactions: {},
            media: null,
            reply: target == null ? null : ReplyQuote(eventId: "$target"),
            readers: [],
            rejected: null,
            myReactions: {},
            tapbacks: {},
            geo: null,
            html: null,
            sender: null,
            senderName: null,
            senderAvatar: null,
            kind: "text",
            edited: false,
          ),
      ], gutter: (e) => e.delivery == Delivery.received,
          ringed: (e) => e.delivery == Delivery.sent);

  const start = (into: false, onward: true, hook: true, joined: false);
  const branch = (into: true, onward: true, hook: true, joined: true);
  const pass = (into: true, onward: true, hook: false, joined: false);
  const end = (into: true, onward: false, hook: true, joined: true);
  const none = (into: false, onward: false, hook: false, joined: false);
  test("shared originals and chains keep each participating bubble hooked", () {
    check(
      lines([null, 0, null, 0, 3]),
    ).deepEquals([start, branch, pass, branch, end]);
  });
  test("unrelated crossing or nested spans never merge into one thread", () {
    check(lines([null, null, 0, 1])).deepEquals([start, pass, end, none]);
    check(lines([null, null, 1, 0])).deepEquals([none, start, end, none]);
  });

  test("your replies join the line; a crossing reply keeps its quote", () {
    // Parker's chat: you reply to yourself past one of your own messages,
    // then they reply to that reply and to your middle message. Your reply
    // joins the line (Eli 12-09: the line is the only reply marker) and
    // theirs carries on from it; the later one would cross your middle
    // message's run, so it keeps its quote.
    check(lines([null, null, 0, 2, null, 1], own: {0, 1, 2})).deepEquals([
      start, pass, branch, end, none, none,
    ]);
    // Back and forth: your newest reply ends the line.
    check(lines([null, 0], own: {1})).deepEquals([start, end]);
    // Their replies to each other still join across your message.
    check(lines([null, null, 0], own: {1})).deepEquals([start, pass, end]);
  });

  testWidgets("adding or removing a gutter leaves row state intact", (t) async {
    Future<void> show(ReplyLine line) => t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ThreadLine(
            into: line.into,
            onward: line.onward,
            hook: line.hook,
            x: 14,
            reach: 18,
            gap: 2,
            buildRow: (key) => TextField(key: key),
          ),
        ),
      ),
    );
    await show(none);
    await t.enterText(find.byType(TextField), "draft");
    await show(pass);
    check(find.text("draft")).findsOne();
    await show(none);
    check(find.text("draft")).findsOne();
  });
}
