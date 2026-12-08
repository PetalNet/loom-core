import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/mentions.dart";

void main() {
  test("an @ that starts a word opens a query up to the caret", () {
    expect(mentionQuery("hi @al", 6), "al");
    expect(mentionQuery("@", 1), "");
    expect(mentionQuery("hi @al there", 12), isNull);
    expect(mentionQuery("mail me@host", 12), isNull);
    // Only the text before the caret counts.
    expect(mentionQuery("hi @alice", 6), "al");
  });

  test("picked names become mention links, longest and whole names only", () {
    const picked = {
      "Ann": "@ann:x.org",
      "Ann Lee": "@annlee:y.net",
    };
    expect(
      withMentions("@Ann Lee and @Ann, not @Anna or me@Ann", picked),
      "[Ann Lee](https://matrix.to/#/@annlee:y.net) and "
      "[Ann](https://matrix.to/#/@ann:x.org), not @Anna or me@Ann",
    );
    expect(withMentions("no one", picked), "no one");
    expect(withMentions("@Bob", picked), "@Bob");
  });

  test("brackets in a name can't break the link", () {
    expect(
      withMentions("hey @[Ops] Sam", {"[Ops] Sam": "@sam:x.org"}),
      "hey [Ops Sam](https://matrix.to/#/@sam:x.org)",
    );
  });
}
