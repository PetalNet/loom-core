import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/mentions.dart";

void main() {
  test("an @ that starts a word opens a query up to the caret", () {
    check(mentionQuery("hi @al", 6)).equals("al");
    check(mentionQuery("@", 1)).equals("");
    check(mentionQuery("hi @al there", 12)).isNull();
    check(mentionQuery("mail me@host", 12)).isNull();
    // Only the text before the caret counts.
    check(mentionQuery("hi @alice", 6)).equals("al");
  });

  test("picked names become mention links, longest and whole names only", () {
    const picked = {
      "Ann": "@ann:x.org",
      "Ann Lee": "@annlee:y.net",
    };
    check(withMentions("@Ann Lee and @Ann, not @Anna or me@Ann", picked))
        .equals(
          "[Ann Lee](https://matrix.to/#/@annlee:y.net) and "
          "[Ann](https://matrix.to/#/@ann:x.org), not @Anna or me@Ann",
        );
    check(withMentions("no one", picked)).equals("no one");
    check(withMentions("@Bob", picked)).equals("@Bob");
  });

  test("brackets in a name can't break the link", () {
    check(withMentions("hey @[Ops] Sam", {"[Ops] Sam": "@sam:x.org"}))
        .equals("hey [Ops Sam](https://matrix.to/#/@sam:x.org)");
  });
}
