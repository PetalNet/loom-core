// Plain message bodies as the bridges send them, drawn in Loom's own type:
// "mathematical" bold and italic letters (Instagram and Google Voice bridges
// use them for names) become ordinary letters with a weight or slant,
// Markdown links become one short tappable link, and bare web addresses
// become tappable as written.
import "package:flutter/gestures.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:material_ui/material_ui.dart";
import "package:url_launcher/url_launcher.dart";

import "html_body.dart";
import "src/app/cursors.dart";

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

/// A Markdown link (label in group 1, URL in 2) or a bare web address.
final _link = RegExp(
  r"\[([^\]\n]+)\]\((https?://[^)\s]+)\)|https?://[^\s<>]+",
  caseSensitive: false,
);

/// How much of a bare address [m] is the link: sentence punctuation after it
/// is not, nor a closing bracket it never opened ("(see https://x.org/a)").
int _bareEnd(Match m) {
  final url = m[0]!;
  var end = url.length;
  while (end > 0) {
    final c = url[end - 1];
    if (".,;:!?'\"".contains(c)) {
      end--;
    } else if (c == ")" &&
        "(".allMatches(url.substring(0, end)).length <
            ")".allMatches(url.substring(0, end)).length) {
      end--;
    } else {
      break;
    }
  }
  return m.start + end;
}

/// The first web link in [text], with whether it is all of the message
/// (ignoring surrounding space) and the domain a Markdown label shows
/// instead of the link ("[paypal.com](https://…)"), for a preview card.
({Uri uri, bool whole, String? shown})? firstLink(String text) {
  for (final m in _link.allMatches(text)) {
    final markdown = m[2] != null;
    final end = markdown ? m.end : _bareEnd(m);
    final uri = Uri.tryParse(markdown ? m[2]! : text.substring(m.start, end));
    if (uri == null || uri.host.isEmpty) continue;
    final whole =
        !markdown &&
        text.substring(0, m.start).trim().isEmpty &&
        text.substring(end).trim().isEmpty;
    return (
      uri: uri,
      whole: whole,
      shown: markdown ? _shownDomain(m[1]!) : null,
    );
  }
  return null;
}

/// Whether a query parameter only tracks who shared or clicked a link
/// (#172's list; the preview service uses the same one).
bool isTracker(String name) {
  final n = name.toLowerCase();
  return n.startsWith("utm_") ||
      const {"fbclid", "gclid", "igsh", "si", "ref_src", "mc_eid"}.contains(n);
}

/// The web links in [text] that carry trackers, except those in [keep]:
/// where each sits, the link without them, and the names removed. Other
/// parameters keep their order and spelling.
List<({int start, int end, String clean, List<String> removed})> trackedLinks(
  String text, {
  Set<String> keep = const {},
}) {
  final out = <({int start, int end, String clean, List<String> removed})>[];
  for (final m in _link.allMatches(text)) {
    final markdown = m[2] != null;
    // A Markdown link ends "(target)"; its target sits before the ")".
    final end = markdown ? m.end - 1 : _bareEnd(m);
    final start = markdown ? end - m[2]!.length : m.start;
    final url = text.substring(start, end);
    if (keep.contains(url)) continue;
    final q = url.indexOf("?");
    if (q < 0) continue;
    final hash = url.indexOf("#", q);
    final query = url.substring(q + 1, hash < 0 ? url.length : hash);
    final removed = <String>[];
    final kept = <String>[];
    for (final part in query.split("&")) {
      if (part.isEmpty) continue;
      final name = Uri.decodeQueryComponent(part.split("=").first);
      isTracker(name) ? removed.add(name) : kept.add(part);
    }
    if (removed.isEmpty) continue;
    final clean =
        url.substring(0, q) +
        (kept.isEmpty ? "" : "?${kept.join("&")}") +
        (hash < 0 ? "" : url.substring(hash));
    out.add((start: start, end: end, clean: clean, removed: removed));
  }
  return out;
}

/// The domain a link label displays: "paypal.com", "www.paypal.com/login"
/// or "https://paypal.com"; null for ordinary words.
String? _shownDomain(String label) {
  final t = label.trim();
  if (!RegExp(r"^(https?://)?[^\s/]+\.[^\s/.]{2,}(/\S*)?$").hasMatch(t)) {
    return null;
  }
  final host = Uri.tryParse(t.contains("://") ? t : "https://$t")?.host;
  return host == null || host.isEmpty ? null : host;
}

final _styled = RegExp(r"[\u{1D400}-\u{1D7FF}\u210E]", unicode: true);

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
String previewOf(String text) =>
    unstyled(text.replaceAllMapped(_mdLink, _label));

String _label(Match m) {
  final label = m[1]!;
  return label.startsWith("https://") || label.startsWith("http://")
      ? shortLink(m[2]!)
      : label;
}

/// Interactive version for a mounted message. Recognizers live as long as
/// their text, including across theme changes, and never belong to previews.
TextSpan useLinkedBodySpan(
  String text,
  TextStyle style, {
  required Color link,
  String? html,
}) {
  // New text drops the old links' recognizers (disposed by the effect below).
  // ignore_keys: text, html
  final taps = useMemoized(() => <Uri, TapGestureRecognizer>{}, [text, html]);
  useEffect(
    () => () {
      for (final tap in taps.values) {
        tap.dispose();
      }
    },
    [taps],
  );
  // Tapping a blocked spoiler reveals the message's spoilers until it
  // leaves the screen; nothing is saved.
  final revealed = useState(false);
  final spoilerTap = useMemoized(TapGestureRecognizer.new);
  useEffect(() => spoilerTap.dispose, const []);
  spoilerTap.onTap = () => revealed.value = true;
  TapGestureRecognizer recognizerFor(Uri uri) => taps.putIfAbsent(
    uri,
    () =>
        TapGestureRecognizer()
          ..onTap = () => launchUrl(uri, mode: LaunchMode.externalApplication),
  );
  return (html == null
          ? null
          : htmlSpan(
              html,
              style,
              link: link,
              recognizerFor: recognizerFor,
              revealSpoilers: revealed.value,
              onSpoiler: spoilerTap,
            )) ??
      bodySpan(text, style, link: link, recognizerFor: recognizerFor);
}

/// [text] as spans in [style]. Mathematical letters keep their weight and
/// slant in the app's own family; Markdown links show their label (or the
/// short URL when the label is a URL) in [link] and open on tap when
/// [recognizerFor] is supplied. Bridge fallbacks are muted italics.
TextSpan bodySpan(
  String text,
  TextStyle style, {
  Color? link,
  Color? muted,
  TapGestureRecognizer Function(Uri)? recognizerFor,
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
  if (!text.contains("[") && !text.contains("://") && !_styled.hasMatch(text)) {
    return TextSpan(text: text, style: style);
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
  for (final m in _link.allMatches(text)) {
    if (m.start < at) continue;
    final markdown = m[2] != null;
    final end = markdown ? m.end : _bareEnd(m);
    final target = markdown ? m[2]! : text.substring(m.start, end);
    plainRun(text.substring(at, m.start));
    final uri = Uri.tryParse(target);
    final tap = uri != null && uri.host.isNotEmpty
        ? recognizerFor?.call(uri)
        : null;
    spans.add(
      TextSpan(
        text: markdown ? unstyled(_label(m)) : target,
        style: TextStyle(
          color: link,
          decoration: tap != null ? TextDecoration.underline : null,
          decorationColor: link,
        ),
        recognizer: tap,
        mouseCursor: tap != null ? linkCursor : null,
      ),
    );
    at = end;
  }
  plainRun(text.substring(at));
  return TextSpan(style: style, children: spans);
}
