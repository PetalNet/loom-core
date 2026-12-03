import "package:emoji_picker_flutter/emoji_picker_flutter.dart"
    show Category, defaultEmojiSet;

import "emoji_aliases.g.dart";
import "style.dart";

Iterable<MapEntry<String, String>> shortcodeMatches(String prefix) sync* {
  final exact = emojiAliases[prefix];
  if (exact != null) yield MapEntry(prefix, exact);
  yield* emojiAliases.entries.where(
    (a) => a.key != prefix && a.key.startsWith(prefix),
  );
}

/// The locked emoji picker (stock1, phone 3): a panel in the keyboard's place
/// under the composer, so the chat and the draft stay visible. A search pill,
/// a category row in the bottom-bar pill style, then the grid. Emoji draw
/// with Noto Color Emoji. Only the emoji data comes from emoji_picker_flutter
/// (MIT); the picker itself is Loom's.
class EmojiPanel extends StatefulWidget {
  const new({required this.onPick, this.popover = false, super.key});
  final ValueChanged<String> onPick;
  final bool popover;

  @override
  State<EmojiPanel> createState() => _EmojiPanelState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(ObjectFlagProperty<ValueChanged<String>>.has("onPick", onPick))
      ..add(DiagnosticsProperty<bool>("popover", popover));
  }
}

const List<(Category?, IconData, String)> _tabs = [
  (null, Symbols.schedule_rounded, "Recent"),
  (Category.SMILEYS, Symbols.sentiment_satisfied_rounded, "Smileys"),
  (Category.ANIMALS, Symbols.pets_rounded, "Animals"),
  (Category.FOODS, Symbols.restaurant_rounded, "Food"),
  (Category.ACTIVITIES, Symbols.sports_soccer_rounded, "Activities"),
  (Category.TRAVEL, Symbols.flight_rounded, "Travel"),
  (Category.OBJECTS, Symbols.lightbulb_rounded, "Objects"),
  (Category.SYMBOLS, Symbols.favorite_rounded, "Symbols"),
];

const double _row = 38;

/// Keyboard-height panels (emoji, attach): 10 top + 44 search + 10 + 44 categories + 6 + four rows + 12 bottom.
const double panelHeight = 10 + 44 + 10 + 44 + 6 + 4 * _row + 12;
const emojiPopoverSize = Size(352, panelHeight + 3 * _row);

/// Recently picked, newest first; shared by every panel in this session.
final _recent = <String>["❤️", "😂", "👍", "😮", "😢", "🙏"];

class _EmojiPanelState extends State<EmojiPanel> {
  int tab = 1;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  List<String> get shown {
    final q = search.text.trim().toLowerCase();
    if (q.isNotEmpty) {
      final alias = q.replaceAll(RegExp(r"^:|:$"), "");
      return {
        if (alias.isNotEmpty) ...shortcodeMatches(alias).map((a) => a.value),
        for (final set in defaultEmojiSet)
          for (final e in set.emoji)
            if (e.name.toLowerCase().contains(q)) e.emoji,
      }.toList();
    }
    final cat = _tabs[tab].$1;
    if (cat == null) return _recent;
    return [
      for (final e
          in defaultEmojiSet.firstWhere((s) => s.category == cat).emoji)
        e.emoji,
    ];
  }

  void pick(String e) {
    _recent
      ..remove(e)
      ..insert(0, e);
    if (_recent.length > 28) _recent.removeLast();
    widget.onPick(e);
  }

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final list = shown;
    return ColoredBox(
      color: s.surfaceContainerLow,
      child: SizedBox(
        // Fixed like a keyboard: search, categories, then exactly four rows
        // of seven (stock1, 3); the grid scrolls inside. At desktop width
        // the panel keeps the mock's phone width.
        height: widget.popover ? emojiPopoverSize.height : panelHeight,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 384),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Column(
                children: [
                  Container(
                    height: 44,
                    decoration: BoxDecoration(
                      color: s.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      spacing: 12,
                      children: [
                        Icon(
                          Symbols.search_rounded,
                          size: 22,
                          color: s.onSurfaceVariant,
                        ),
                        Expanded(
                          child: TextField(
                            controller: search,
                            onChanged: (_) => setState(() {}),
                            style: type(15, FontWeight.w400, s.onSurface),
                            decoration: InputDecoration(
                              hintText: "Search emoji",
                              hintStyle: type(
                                15,
                                FontWeight.w400,
                                s.onSurfaceVariant,
                              ),
                              isDense: true,
                              filled: false,
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              contentPadding: EdgeInsets.zero,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: s.surfaceContainer,
                      borderRadius: BorderRadius.circular(22),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        for (final (i, t) in _tabs.indexed)
                          Tooltip(
                            message: t.$3,
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => setState(() {
                                tab = i;
                                search.clear();
                              }),
                              child: Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: i == tab && search.text.isEmpty
                                      ? s.secondaryContainer
                                      : null,
                                ),
                                child: Icon(
                                  t.$2,
                                  size: 20,
                                  fill: i == tab && search.text.isEmpty ? 1 : 0,
                                  color: i == tab && search.text.isEmpty
                                      ? s.onSecondaryContainer
                                      : s.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: GridView.builder(
                      padding: EdgeInsets.zero,
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: widget.popover ? 8 : 7,
                        mainAxisExtent: _row,
                      ),
                      itemCount: list.length,
                      itemBuilder: (c, i) => InkWell(
                        customBorder: const CircleBorder(),
                        onTap: () => pick(list[i]),
                        child: Center(
                          child: Text(
                            list[i],
                            style: const TextStyle(
                              fontFamily: emojiFamily,
                              fontSize: 26,
                              height: 1,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<int>("tab", tab))
      ..add(DiagnosticsProperty<TextEditingController>("search", search))
      ..add(IterableProperty<String>("shown", shown));
  }
}
