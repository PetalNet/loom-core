import "package:checks/checks.dart";
import "package:flutter/gestures.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/html_body.dart";
import "package:material_ui/material_ui.dart";

const _style = TextStyle(fontSize: 15, color: Color(0xff000000));
const _link = Color(0xff0000ff);

TextSpan _span(String html) => htmlSpan(
  html,
  _style,
  link: _link,
  recognizerFor: (_) => TapGestureRecognizer(),
)!;

/// The leaf span whose text is exactly [text], with the styles of every span
/// above it merged in.
(TextStyle, GestureRecognizer?) _leaf(InlineSpan root, String text) {
  (TextStyle, GestureRecognizer?)? found;
  void walk(InlineSpan s, TextStyle st) {
    if (s is! TextSpan) return;
    final here = st.merge(s.style);
    if (s.text == text) found = (here, s.recognizer);
    for (final c in s.children ?? const <InlineSpan>[]) {
      walk(c, here);
    }
  }

  walk(root, const TextStyle());
  return found ?? (throw StateError("no span reads '$text'"));
}

void main() {
  test("Element's Markdown output reads as written, with its blocks", () {
    // What `text_markdown` sends for "Hi **there**\n\n- a\n- b\n\n> q".
    const html =
        "<p>Hi <strong>there</strong></p>\n<ul>\n<li>a</li>\n<li>b</li>\n</ul>\n"
        "<blockquote>\n<p>q</p>\n</blockquote>\n";
    final span = _span(html);
    check(span.toPlainText()).equals("Hi there\n\n• a\n• b\n\n▎ q");
    check(_leaf(span, "there").$1.fontWeight).equals(FontWeight.w700);
    check(_leaf(span, "Hi ").$1.fontWeight).isNull();
  });

  test("code keeps its lines and blank lines in the mono face", () {
    final span = _span("<pre><code>x = 1\n\n  y\n</code></pre><p>after</p>");
    check(span.toPlainText()).equals("x = 1\n\n  y\n\nafter");
    check(_leaf(span, "  y").$1.fontFamily).equals(monoFamily);
    check(_leaf(span, "after").$1.fontFamily).isNull();
    final inline = _span("run <code>ls  -a</code> now");
    check(inline.toPlainText()).equals("run ls -a now");
    check(_leaf(inline, "ls -a").$1.fontFamily).equals(monoFamily);
  });

  test("breaks, numbering and spacing follow the HTML", () {
    check(_span("a<br><br>b").toPlainText()).equals("a\n\nb");
    check(_span("a<br>b").toPlainText()).equals("a\nb");
    check(_span("<p>one\n   two</p>").toPlainText()).equals("one two");
    check(
      _span('<ol start="3"><li>x</li><li>y<ul><li>z</li></ul></li></ol>')
          .toPlainText(),
    ).equals("3. x\n4. y\n    • z");
    check(_span("<del>old</del> <em>new</em>").toPlainText()).equals("old new");
  });

  test("only web links are tappable; their text is not linked twice", () {
    final span = _span(
      '<a href="https://example.org/a">the site</a> and '
      '<a href="javascript:alert(1)">bad</a>',
    );
    check(span.toPlainText()).equals("the site and bad");
    final (site, tap) = _leaf(span, "the site");
    check(tap).isNotNull();
    check(site.color).equals(_link);
    check(_leaf(span, "bad").$2).isNull();
  });

  test("nothing to show gives null, so the plain body is drawn", () {
    check(htmlSpan("<mx-reply><a>quote</a></mx-reply> ", _style, link: _link))
        .isNull();
  });

  test("spoilers stay blocked out until revealed, then read normally", () {
    final tap = TapGestureRecognizer();
    const html = 'Ending: <span data-mx-spoiler="">he lives</span>.';
    final hidden = htmlSpan(html, _style, link: _link, onSpoiler: tap)!;
    check(hidden.toPlainText()).equals("Ending: he lives.");
    final (style, recognizer) = _leaf(hidden, "he lives");
    check(style.color!.a).equals(0);
    check(recognizer).identicalTo(tap);
    check(_leaf(hidden, "Ending: ").$1.color).equals(_style.color);
    final shown = htmlSpan(html, _style, link: _link, revealSpoilers: true)!;
    final (open, none) = _leaf(shown, "he lives");
    check(open.color).equals(_style.color);
    check(none).isNull();
    tap.dispose();
  });
}
