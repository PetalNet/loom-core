import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/features/composer/presentation/mentions.dart";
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
    check(mentionLabel("Noor | 🟢 87% weekly left", "@noor:beeper.com"))
        .equals("Noor");
    check(mentionLabel("Ann Lee", "@annlee:y.net")).equals("Ann Lee");
    check(mentionLabel(" | away", "@sam:x.org")).equals("sam");
  });

  test("a new mention cannot reassign a restored draft's old pill", () {
    final draft = MentionController(pill: (_) => const SizedBox())
      ..text = "old \uE000 new ";
    addTearDown(draft.dispose);
    final String token = draft.add((
      userId: "@sam:x.org",
      label: "Sam",
      avatar: null,
    ));
    check(draft.toMarkdown("${draft.text}$token"))
        .equals("old  new [Sam](https://matrix.to/#/@sam:x.org)");
  });

  test("pills send as links, take one character, and unknown ones drop", () {
    final draft = MentionController(pill: (_) => const SizedBox());
    final String noor = draft.add((
      userId: "@noor:beeper.com",
      label: "Noor",
      avatar: null,
    ));
    final String ops = draft.add((
      userId: "@sam:x.org",
      label: "[Ops] Sam",
      avatar: null,
    ));
    check(noor.length).equals(1);
    check(noor).not((it) => it.equals(ops));
    check(draft.toMarkdown("hey $noor and $ops, \uE7FF bye")).equals(
      "hey [Noor](https://matrix.to/#/@noor:beeper.com) and "
      "[Ops Sam](https://matrix.to/#/@sam:x.org),  bye",
    );
    check(draft.toMarkdown("no one")).equals("no one");
  });
}
