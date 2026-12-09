// A message's HTML `formatted_body` (#29), drawn as spans in Loom's own type.
// The core hands over HTML the SDK has already sanitized to the Matrix spec's
// tags; this draws that subset: bold, italic, underline, strikethrough,
// inline and block code, links, quotes, lists, headings, rules and breaks.
// Everything stays one span tree, so Show more/less and selection still work.
import "dart:math";

import "package:flutter/gestures.dart";
import "package:html/dom.dart" as dom;
import "package:html/parser.dart" show parseFragment;
import "package:material_ui/material_ui.dart";

import "body_text.dart";
import "src/app/cursors.dart";

const monoFamily = "IBM Plex Mono";

/// [html] as spans in [style], or null when it has no text to show. Text
/// outside links goes through [bodySpan], so bare addresses still link and
/// mathematical letters keep their weight and slant.
///
/// Spoilers are blocked out until [revealSpoilers]; [onSpoiler] is the tap
/// on a blocked spoiler that should reveal them.
TextSpan? htmlSpan(
  String html,
  TextStyle style, {
  required Color link,
  TapGestureRecognizer Function(Uri)? recognizerFor,
  bool revealSpoilers = false,
  GestureRecognizer? onSpoiler,
}) {
  final w = _Writer(style, link, recognizerFor, revealSpoilers, onSpoiler)
    ..children(parseFragment(html), const TextStyle());
  return w.out.isEmpty ? null : TextSpan(style: style, children: w.out);
}

class _Writer {
  new(
    this.base,
    this.link,
    this.recognizerFor,
    this.revealSpoilers,
    this.onSpoiler,
  );
  final TextStyle base;
  final Color link;
  final TapGestureRecognizer Function(Uri)? recognizerFor;
  final bool revealSpoilers;
  final GestureRecognizer? onSpoiler;

  /// Inside a spoiler that is still blocked out.
  bool _hidden = false;
  final out = <InlineSpan>[];

  /// Line breaks owed before the next text, so blocks never leave a
  /// leading or trailing blank line.
  int _owed = 0;
  bool _lineStart = true;
  bool _space = false;
  int _quote = 0;
  bool _pre = false;
  Uri? _href;

  /// null for a bulleted list, else the next number.
  final _lists = <int?>[];

  Color get _ink => base.color ?? link;

  void children(dom.Node n, TextStyle st) {
    for (final c in n.nodes) {
      node(c, st);
    }
  }

  void _block(int lines) {
    if (out.isNotEmpty) _owed = max(_owed, lines);
  }

  /// Blank line between top-level blocks, a plain break inside lists and
  /// quotes.
  int get _gap => _lists.isEmpty && _quote == 0 ? 2 : 1;

  /// Pays the owed line breaks, then starts a quoted line with its bars.
  void _open() {
    if (_owed > 0) {
      out.add(TextSpan(text: "\n" * _owed));
      _owed = 0;
      _lineStart = true;
    }
    if (_lineStart && _quote > 0) {
      out.add(
        TextSpan(
          text: "▎ " * _quote,
          style: TextStyle(color: _ink.withValues(alpha: .45)),
        ),
      );
    }
    _lineStart = false;
  }

  void _raw(String s, TextStyle st) {
    _open();
    out.add(TextSpan(text: s, style: st));
  }

  void _text(String text, TextStyle st) {
    if (_pre) {
      final lines = text.split("\n");
      for (var i = 0; i < lines.length; i++) {
        if (i > 0 && out.isNotEmpty) _owed++;
        if (lines[i].isNotEmpty) _raw(lines[i], st);
      }
      return;
    }
    var s = text.replaceAll(RegExp(r"\s+"), " ");
    if ((_lineStart || _owed > 0 || _space) && s.startsWith(" ")) {
      s = s.substring(1);
    }
    if (s.isEmpty) return;
    _open();
    final href = _href;
    if (_hidden) {
      // A solid block in the text's own colour; the words stay in the span
      // for layout but can't be read until the message is tapped.
      out.add(
        TextSpan(
          text: s,
          style: st.merge(
            TextStyle(
              color: const Color(0x00000000),
              backgroundColor: _ink.withValues(alpha: .85),
              decoration: TextDecoration.none,
            ),
          ),
          recognizer: onSpoiler,
        ),
      );
    } else if (href == null) {
      out.add(bodySpan(s, st, link: link, recognizerFor: recognizerFor));
    } else {
      final tap = href.host.isNotEmpty ? recognizerFor?.call(href) : null;
      out.add(
        TextSpan(
          text: s,
          style: st.merge(
            TextStyle(
              color: link,
              decoration: tap != null ? TextDecoration.underline : null,
              decorationColor: link,
            ),
          ),
          recognizer: tap,
          mouseCursor: tap != null ? linkCursor : null,
        ),
      );
    }
    _space = s.endsWith(" ");
  }

  void node(dom.Node n, TextStyle st) {
    if (n is dom.Text) return _text(n.text, st);
    if (n is! dom.Element) return;
    final tag = n.localName;
    switch (tag) {
      case "mx-reply" || "script" || "style":
        return;
      case "br":
        // Each break counts, so two in a row leave a blank line.
        if (out.isNotEmpty) _owed++;
        _space = false;
      case "b" || "strong":
        children(n, st.merge(const TextStyle(fontWeight: FontWeight.w700)));
      case "i" || "em" || "cite":
        children(n, st.merge(const TextStyle(fontStyle: FontStyle.italic)));
      case "u" || "ins":
        children(
          n,
          st.merge(const TextStyle(decoration: TextDecoration.underline)),
        );
      case "del" || "s" || "strike":
        children(
          n,
          st.merge(const TextStyle(decoration: TextDecoration.lineThrough)),
        );
      case "code" when !_pre:
        children(n, st.merge(_code));
      case "pre":
        _block(_gap);
        _pre = true;
        children(n, st.merge(_code));
        _pre = false;
        _block(_gap);
      case "a":
        final href = Uri.tryParse(n.attributes["href"] ?? "");
        final outer = _href;
        _href =
            href != null &&
                const {"http", "https", "mailto"}.contains(href.scheme)
            ? href
            : null;
        // A mention (matrix.to) or a link we can't open still reads as one.
        children(
          n,
          _href == null && href != null
              ? st.merge(TextStyle(color: link, fontWeight: FontWeight.w600))
              : st,
        );
        _href = outer;
      case "h1" || "h2" || "h3" || "h4" || "h5" || "h6":
        _block(_gap);
        final scale = switch (tag) {
          "h1" => 1.3,
          "h2" => 1.2,
          "h3" => 1.1,
          _ => 1.0,
        };
        children(
          n,
          st.merge(
            TextStyle(
              fontWeight: FontWeight.w700,
              fontSize: (base.fontSize ?? 14) * scale,
            ),
          ),
        );
        _block(_gap);
      case "blockquote":
        _block(_gap);
        _quote++;
        children(n, st.merge(TextStyle(color: _ink.withValues(alpha: .8))));
        _quote--;
        _block(_gap);
      case "ul" || "ol":
        _block(_gap);
        _lists.add(
          tag == "ol" ? int.tryParse(n.attributes["start"] ?? "") ?? 1 : null,
        );
        children(n, st);
        _lists.removeLast();
        _block(_gap);
      case "li":
        _block(1);
        final number = _lists.isEmpty ? null : _lists.last;
        if (_lists.isNotEmpty && number != null) {
          _lists[_lists.length - 1] = number + 1;
        }
        _raw(
          "${"    " * max(0, _lists.length - 1)}${number == null ? "•" : "$number."} ",
          st,
        );
        _space = true;
        children(n, st);
        _block(1);
      case "hr":
        _block(_gap);
        _raw("———", TextStyle(color: _ink.withValues(alpha: .45)));
        _block(_gap);
      case "tr":
        _block(1);
        var first = true;
        for (final cell in n.children) {
          if (!first) _raw("   ", st);
          first = false;
          node(cell, st);
        }
        _block(1);
      case "th":
        children(n, st.merge(const TextStyle(fontWeight: FontWeight.w700)));
      case "summary":
        _block(1);
        children(n, st.merge(const TextStyle(fontWeight: FontWeight.w700)));
        _block(1);
      case "img":
        _text(n.attributes["alt"] ?? n.attributes["title"] ?? "", st);
      case "span" when n.attributes.containsKey("data-mx-spoiler"):
        if (revealSpoilers) {
          children(
            n,
            st.merge(TextStyle(backgroundColor: _ink.withValues(alpha: .14))),
          );
        } else {
          final outer = _hidden;
          _hidden = true;
          children(n, st);
          _hidden = outer;
        }
      case "p" || "div" || "table" || "details" || "caption":
        _block(_gap);
        children(n, st);
        _block(_gap);
      default:
        children(n, st);
    }
  }

  TextStyle get _code => TextStyle(
    fontFamily: monoFamily,
    fontSize: (base.fontSize ?? 14) * .92,
    backgroundColor: _ink.withValues(alpha: .1),
  );
}
