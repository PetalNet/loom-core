import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/mentions.dart";
import "package:material_ui/material_ui.dart";

void main() {
  test("an @ that starts a word opens a query up to the caret", () {
    check(mentionQuery("hi @al", 6)).equals("al");
    check(mentionQuery("@", 1)).equals("");
    check(mentionQuery("hi @al there", 12)).isNull();
    check(mentionQuery("mail me@host", 12)).isNull();
    // Only the text before the caret counts.
    check(mentionQuery("hi @alice", 6)).equals("al");
  });

  test("a pill shows the name before a bot's status, else the localpart", () {
    check(
      mentionLabel("Janet | 🟢 87% weekly left", "@janet:beeper.com"),
    ).equals("Janet");
    check(mentionLabel("Ann Lee", "@annlee:y.net")).equals("Ann Lee");
    check(mentionLabel(" | away", "@sam:x.org")).equals("sam");
  });

  test("pills send as links, take one character, and unknown ones drop", () {
    final draft = MentionController(pill: (_) => const SizedBox());
    final janet = draft.add((
      userId: "@janet:beeper.com",
      label: "Janet",
      avatar: null,
    ));
    final ops = draft.add((
      userId: "@sam:x.org",
      label: "[Ops] Sam",
      avatar: null,
    ));
    check(janet.length).equals(1);
    check(janet).not((it) => it.equals(ops));
    check(draft.toMarkdown("hey $janet and $ops, \uE7FF bye")).equals(
      "hey [Janet](https://matrix.to/#/@janet:beeper.com) and "
      "[Ops Sam](https://matrix.to/#/@sam:x.org),  bye",
    );
    check(draft.toMarkdown("no one")).equals("no one");
  });
}
