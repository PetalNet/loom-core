// @mentions in the composer (#140): the "@query" being typed, and the
// pills picked from it, which become Matrix mentions at send. The core puts
// each matrix.to user link in `m.mentions`, so the person is notified, and
// shows only the name in the plain body.

import "package:flutter/widgets.dart";

import "../../conversation/domain/sender_label.dart";

/// The text after an "@" that starts a word and runs to [caret], or null
/// when the caret isn't in one. "@" alone gives "".
String? mentionQuery(String text, int caret) {
  if (caret < 0 || caret > text.length) return null;
  return _query.firstMatch(text.substring(0, caret))?.group(1);
}

final _query = RegExp(r"(?:^|\s)@([^\s@]{0,40})$");

/// A picked person: who, the short name on their pill, and their avatar.
typedef Mention = ({String userId, String label, String? avatar});

/// Who "@room" names in place of a user ID (#239): everyone in the room.
/// The core sends its link as the words "@room" with `m.mentions.room` set.
const roomMention = "@room";

/// Whether the picker offers the whole room for the query [q].
bool roomMentionMatches(String q) {
  final String l = q.toLowerCase();
  return "room".startsWith(l) || "everyone".startsWith(l);
}

/// The name a pill shows: the display name up to " | ", where bots put a
/// status ("Ops bot | 🟢 87% weekly left"), else the user ID's localpart.
String mentionLabel(String name, String userId) {
  final String short = name.split(" | ").first.trim();
  return short.isNotEmpty ? short : formatSenderId(userId);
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
    // A restored draft can contain tokens from another controller. Reusing
    // one would silently turn an old mention into the newly picked person.
    final int start = _next;
    do {
      final ch = String.fromCharCode(_next);
      _next = _next == _lastPill ? _firstPill : _next + 1;
      if (text.contains(ch)) continue;
      _mentions[ch] = m;
      return ch;
    } while (_next != start);
    // Even a draft occupying the entire token range can use a plain link.
    return _link(m);
  }

  static String _link(Mention p) {
    final String label = p.label.replaceAll(RegExp(r"[\[\]]"), "");
    return "[$label](https://matrix.to/#/${p.userId})";
  }

  /// [text] as Markdown: each pill a matrix.to link named by its label.
  /// A pill this controller doesn't know, as from a draft saved before a
  /// reload, is dropped rather than sent as an unreadable character.
  String toMarkdown(String text) => text.replaceAllMapped(_pills, (m) {
    final Mention? p = _mentions[m[0]];
    return p == null ? "" : _link(p);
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
        final Mention? p = _mentions[m[0]];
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
