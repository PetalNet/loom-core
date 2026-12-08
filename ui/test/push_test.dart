import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/push.dart";

void main() {
  Stacked m(int ts, {String sender = "@eli:x"}) => (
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
    check(shown.map((s) => s.ts)).deepEquals([
      for (var ts = 3; ts <= stackLimit + 2; ts++) ts,
    ]);
  });

  test("a redelivered push does not repeat its message", () {
    final once = stack([m(1), m(2, sender: "@parker:x")], m(2));
    check(once.map((s) => (s.ts, s.senderId))).deepEquals([
      (1, "@eli:x"),
      (2, "@parker:x"),
      (2, "@eli:x"),
    ]);
    check(stack(once, m(2)).length).equals(3);
  });
}
