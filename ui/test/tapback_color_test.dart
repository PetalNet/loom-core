import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/style.dart";
import "package:loom_ui_shell/tapback.dart";

void main() {
  const me = "@me:example.org";
  const ines = "@ines:example.org";
  const theo = "@theo:example.org";
  final cs = theme(night: true).colorScheme;

  Event on({
    required bool own,
    required Map<String, List<String>> reactions,
    Map<String, String> mine = const {},
  }) => (
    roomId: "room",
    id: "e",
    eventId: "e",
    body: "",
    time: DateTime(2026),
    delivery: own ? Delivery.sent : Delivery.received,
    readAt: null,
    reactions: reactions,
    media: null,
    reply: null,
    readers: [],
    rejected: null,
    myReactions: mine,
    tapbacks: {},
    geo: null,
    html: null,
    sender: own ? me : ines,
    senderName: null,
    senderAvatar: null,
    kind: "text",
    edited: false,
  );

  Color fill(Event e, String key) =>
      tapbackFill(cs, tapbacksOf(e).firstWhere((t) => t.key == key));

  test("someone else's reaction on my message takes their colour", () {
    final e = on(
      own: true,
      reactions: {
        "❤️": [ines],
      },
    );
    check(fill(e, "❤️")).equals(nameHue(ines));
    check(fill(e, "❤️")).not((it) => it.equals(cs.primary));
  });

  test("my reaction on their message keeps my colour", () {
    final e = on(
      own: false,
      reactions: {
        "👍": [me],
      },
      mine: {"👍": "sent"},
    );
    check(fill(e, "👍")).equals(cs.primary);
  });

  test("several reactors take the first one's colour, unless one is me", () {
    final e = on(
      own: true,
      reactions: {
        "😂": [theo, ines],
        "👍": [ines, me],
      },
      mine: {"👍": "sent"},
    );
    check(fill(e, "😂")).equals(nameHue(theo));
    check(fill(e, "👍")).equals(cs.primary);
  });
}
