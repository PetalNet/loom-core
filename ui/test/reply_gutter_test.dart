import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/message_parts.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  List<ReplyLine> lines(List<int?> targets) => nearbyReplyLines([
    for (final (i, target) in targets.indexed)
      (
        roomId: "room",
        id: "$i",
        eventId: "$i",
        body: "",
        time: DateTime(2026),
        delivery: Delivery.received,
        readAt: null,
        reactions: {},
        media: null,
        reply: target == null ? null : ReplyQuote(eventId: "$target"),
        readers: [],
        rejected: null,
        myReactions: {},
        tapbacks: {},
        geo: null,
        sender: null,
        senderName: null,
        senderAvatar: null,
      ),
  ]);

  const start = (into: false, onward: true, hook: true);
  const branch = (into: true, onward: true, hook: true);
  const pass = (into: true, onward: true, hook: false);
  const end = (into: true, onward: false, hook: true);
  const none = (into: false, onward: false, hook: false);
  test("shared originals and chains keep each participating bubble hooked", () {
    expect(lines([null, 0, null, 0, 3]), [start, branch, pass, branch, end]);
  });
  test("unrelated crossing or nested spans never merge into one thread", () {
    expect(lines([null, null, 0, 1]), [start, pass, end, none]);
    expect(lines([null, null, 1, 0]), [none, start, end, none]);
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
    expect(find.text("draft"), findsOneWidget);
    await show(none);
    expect(find.text("draft"), findsOneWidget);
  });
}
