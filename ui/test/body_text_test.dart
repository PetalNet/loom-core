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
    expect(previewOf(raw), visible);
    expect(bodySpan(raw, const TextStyle()).toPlainText(), visible);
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
    expect(span.toPlainText(), "bad ok");
    expect(urls, [Uri.parse("https://example.org")]);
  });
}
