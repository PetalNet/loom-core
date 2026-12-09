// @mentions in the composer (#140): the "@query" being typed, and the
// pills picked from it, which become Matrix mentions at send. The core puts
// each matrix.to user link in `m.mentions`, so the person is notified, and
// shows only the name in the plain body.

import "package:flutter/widgets.dart";

/// The text after an "@" that starts a word and runs to [caret], or null
/// when the caret isn't in one. "@" alone gives "".
String? mentionQuery(String text, int caret) {
  if (caret < 0 || caret > text.length) return null;
  return _query.firstMatch(text.substring(0, caret))?.group(1);
}

final _query = RegExp(r"(?:^|\s)@([^\s@]{0,40})$");

/// A picked person: who, the short name on their pill, and their avatar.
typedef Mention = ({String userId, String label, String? avatar});

/// The name a pill shows: the display name up to " | ", where bots put a
/// status ("Janet | 🟢 87% weekly left"), else the user ID's localpart.
String mentionLabel(String name, String userId) {
  final short = name.split(" | ").first.trim();
  return short.isNotEmpty
      ? short
      : userId.split(":").first.replaceFirst("@", "");
}

const _firstPill = 0xE000;
const _lastPill = 0xF8FF;

/// The composer's text, where each mention is one private-use character
/// drawn as [pill]: the caret can't land inside it, and one backspace
/// deletes it whole (Eli 12-08).
class MentionController extends TextEditingController {
  new({required this.pill});

  final Widget Function(Mention) pill;
  final Map<String, Mention> _mentions = {};
  int _next = _firstPill;

  /// The character that stands for [m] in the text.
  String add(Mention m) {
    final ch = String.fromCharCode(_next);
    _next = _next == _lastPill ? _firstPill : _next + 1;
    _mentions[ch] = m;
    return ch;
  }

  /// [text] as Markdown: each pill a matrix.to link named by its label.
  /// A pill this controller doesn't know, as from a draft saved before a
  /// reload, is dropped rather than sent as an unreadable character.
  String toMarkdown(String text) => text.replaceAllMapped(_pills, (m) {
    final p = _mentions[m[0]];
    if (p == null) return "";
    final label = p.label.replaceAll(RegExp(r"[\[\]]"), "");
    return "[$label](https://matrix.to/#/${p.userId})";
  });

  static final _pills = RegExp("[\uE000-\uF8FF]");

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    required bool withComposing,
    TextStyle? style,
  }) {
    if (!_pills.hasMatch(text)) {
      return super.buildTextSpan(
        context: context,
        style: style,
        withComposing: withComposing,
      );
    }
    final spans = <InlineSpan>[];
    text.splitMapJoin(
      _pills,
      onMatch: (m) {
        final p = _mentions[m[0]];
        spans.add(
          p == null
              ? const TextSpan(text: "\uFFFD")
              : WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: pill(p),
                ),
        );
        return "";
      },
      onNonMatch: (s) {
        if (s.isNotEmpty) spans.add(TextSpan(text: s));
        return "";
      },
    );
    return TextSpan(style: style, children: spans);
  }
}
