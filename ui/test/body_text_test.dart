import "package:checks/checks.dart";
import "package:flutter/gestures.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/body_text.dart";
import "package:material_ui/material_ui.dart";

void main() {
  test("search preview and message agree on bridge names and link labels", () {
    const raw =
        "𝐀: [httpbin docs](https://example.org/x?q=1) or "
        "[https://example.org](https://www.example.org/y/)";
    const visible = "A: httpbin docs or example.org/y";
    check(previewOf(raw)).equals(visible);
    check(bodySpan(raw, const TextStyle()).toPlainText()).equals(visible);
  });

  test("an invalid HTTP destination leaves the label without a tap target", () {
    final urls = <Uri>[];
    final tap = TapGestureRecognizer();
    addTearDown(tap.dispose);
    final span = bodySpan(
      "[bad](http://[bad) [ok](https://example.org)",
      const TextStyle(),
      recognizerFor: (uri) {
        urls.add(uri);
        return tap;
      },
    );
    check(span.toPlainText()).equals("bad ok");
    check(urls).deepEquals([Uri.parse("https://example.org")]);
  });

  test("bare web addresses link as written, without trailing punctuation", () {
    final urls = <Uri>[];
    final taps = <TapGestureRecognizer>[];
    addTearDown(() {
      for (final t in taps) {
        t.dispose();
      }
    });
    const raw =
        "https://www.androidauthority.com/google-messages-web-3742511/\n"
        "See https://example.org/a. Or (https://example.org/b), "
        "https://en.wikipedia.org/wiki/Loom_(disambiguation)! "
        "and [docs](https://example.org/c) ftp://no.example";
    final span = bodySpan(
      raw,
      const TextStyle(),
      recognizerFor: (uri) {
        urls.add(uri);
        final tap = TapGestureRecognizer();
        taps.add(tap);
        return tap;
      },
    );
    check(span.toPlainText())
        .equals(raw.replaceFirst("[docs](https://example.org/c)", "docs"));
    check(urls.map((u) => u.toString())).deepEquals([
      "https://www.androidauthority.com/google-messages-web-3742511/",
      "https://example.org/a",
      "https://example.org/b",
      "https://en.wikipedia.org/wiki/Loom_(disambiguation)",
      "https://example.org/c",
    ]);
  });
}
