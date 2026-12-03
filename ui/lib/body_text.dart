// Plain message bodies as the bridges send them, drawn in Loom's own type:
// "mathematical" bold and italic letters (Instagram and Google Voice bridges
// use them for names) become ordinary letters with a weight or slant, and
// Markdown links become one short tappable link.
import "package:flutter/gestures.dart";
import "package:material_ui/material_ui.dart";
import "package:url_launcher/url_launcher.dart";

/// A run of the Mathematical Alphanumeric Symbols block: its first code
/// point, the ASCII it stands for, and how it is styled.
const _blocks = [
  (
    0x1D400,
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
    true,
    false,
  ),
  (
    0x1D434,
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
    false,
    true,
  ),
  (0x1D468, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", true, true),
  (
    0x1D5A0,
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
    false,
    false,
  ),
  (
    0x1D5D4,
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
    true,
    false,
  ),
  (
    0x1D608,
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz",
    false,
    true,
  ),
  (0x1D63C, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz", true, true),
  (0x1D7CE, "0123456789", true, false),
  (0x1D7E2, "0123456789", false, false),
  (0x1D7EC, "0123456789", true, false),
];

/// The ASCII letter a mathematical letter stands for, with its style.
(String, bool, bool)? _plainOf(int rune) {
  // The italic h has its own code point outside the block.
  if (rune == 0x210E) return ("h", false, true);
  for (final (start, chars, bold, italic) in _blocks) {
    final i = rune - start;
    if (i >= 0 && i < chars.length) return (chars[i], bold, italic);
  }
  return null;
}

/// [text] with mathematical letters turned back into ASCII, for search,
/// copying and one-line previews.
String unstyled(String text) {
  if (!text.runes.any((r) => r > 0xFFFF || r == 0x210E)) return text;
  final b = StringBuffer();
  for (final r in text.runes) {
    b.write(_plainOf(r)?.$1 ?? String.fromCharCode(r));
  }
  return b.toString();
}

/// A bridge's stand-in for content it can't carry, such as Google Voice's
/// "Unknown message type, please view it on the Google Voice app".
bool isBridgeFallback(String text) {
  final t = text.trim();
  return t.startsWith("Unknown message type") ||
      RegExp("^Please view (it|this message) (on|in) ").hasMatch(t);
}

final _mdLink = RegExp(r"\[([^\]\n]+)\]\((https?://[^)\s]+)\)");

/// A link's short form: its domain and path, without "www.", the query or
/// a trailing slash.
String shortLink(String url) {
  final u = Uri.tryParse(url);
  if (u == null || u.host.isEmpty) return url;
  final host = u.host.startsWith("www.") ? u.host.substring(4) : u.host;
  final path = u.path.endsWith("/")
      ? u.path.substring(0, u.path.length - 1)
      : u.path;
  return "$host$path";
}

/// [text] for a one-line preview: plain letters, links shortened.
String previewOf(String text) => unstyled(
  text.replaceAllMapped(_mdLink, (m) {
    final label = m[1]!;
    return label.startsWith("http") ? shortLink(m[2]!) : label;
  }),
);

/// [text] as spans in [style]. Mathematical letters keep their weight and
/// slant in the app's own family; Markdown links show their label (or the
/// short URL when the label is a URL) in [link] and open on tap when
/// [tappable]. Bridge fallbacks are muted italics.
TextSpan bodySpan(
  String text,
  TextStyle style, {
  Color? link,
  Color? muted,
  bool tappable = false,
}) {
  if (isBridgeFallback(text)) {
    return TextSpan(
      text: text,
      style: style.copyWith(
        fontStyle: FontStyle.italic,
        color: muted ?? style.color?.withValues(alpha: .6),
      ),
    );
  }
  final spans = <InlineSpan>[];
  void plainRun(String s) {
    final b = StringBuffer();
    (bool, bool) cur = (false, false);
    void flush() {
      if (b.isEmpty) return;
      spans.add(
        TextSpan(
          text: b.toString(),
          style: cur == (false, false)
              ? null
              : TextStyle(
                  fontWeight: cur.$1 ? FontWeight.w700 : null,
                  fontStyle: cur.$2 ? FontStyle.italic : null,
                ),
        ),
      );
      b.clear();
    }

    for (final r in s.runes) {
      final p = _plainOf(r);
      final st = p == null ? (false, false) : (p.$2, p.$3);
      if (st != cur) {
        flush();
        cur = st;
      }
      b.write(p?.$1 ?? String.fromCharCode(r));
    }
    flush();
  }

  var at = 0;
  for (final m in _mdLink.allMatches(text)) {
    plainRun(text.substring(at, m.start));
    final url = m[2]!;
    final label = m[1]!.startsWith("http") ? shortLink(url) : unstyled(m[1]!);
    spans.add(
      TextSpan(
        text: label,
        style: TextStyle(
          color: link,
          decoration: tappable ? TextDecoration.underline : null,
          decorationColor: link,
        ),
        recognizer: tappable
            ? (TapGestureRecognizer()
                ..onTap = () => launchUrl(
                  Uri.parse(url),
                  mode: LaunchMode.externalApplication,
                ))
            : null,
      ),
    );
    at = m.end;
  }
  plainRun(text.substring(at));
  return TextSpan(style: style, children: spans);
}
