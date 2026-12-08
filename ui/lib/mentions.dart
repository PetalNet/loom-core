// @mentions in the composer (#140): the "@query" being typed, and the
// Markdown links that turn picked names into Matrix mentions at send. The
// core puts each matrix.to user link in `m.mentions`, so the person is
// notified, and shows only the name in the plain body.

/// The text after an "@" that starts a word and runs to [caret], or null
/// when the caret isn't in one. "@" alone gives "".
String? mentionQuery(String text, int caret) {
  if (caret < 0 || caret > text.length) return null;
  return _query.firstMatch(text.substring(0, caret))?.group(1);
}

final _query = RegExp(r"(?:^|\s)@([^\s@]{0,40})$");

/// [text] with each "@Name" in [picked] (name to Matrix user ID) as a
/// mention link. Longer names go first, so "@Ann Lee" wins over "@Ann",
/// and a name only matches whole: "@Ann" leaves "@Anna" alone.
String withMentions(String text, Map<String, String> picked) {
  if (picked.isEmpty || !text.contains("@")) return text;
  final names = picked.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  final pattern = RegExp(
    "(?<=^|[\\s(])@(${names.map(RegExp.escape).join("|")})(?![\\p{L}\\p{N}_])",
    unicode: true,
  );
  return text.replaceAllMapped(pattern, (m) {
    final name = m[1]!;
    final label = name.replaceAll(RegExp(r"[\[\]]"), "");
    return "[$label](https://matrix.to/#/${picked[name]})";
  });
}
