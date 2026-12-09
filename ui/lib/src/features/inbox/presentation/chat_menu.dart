import "dart:async";
import "dart:math" as math;
import "dart:ui" show ImageFilter;

import "../../../../message_menu.dart" show MenuRow;
import "../../../../style.dart";

enum ChatAction { pin, mute, read, archive, low, combine, split }

extension ChatMenu on BuildContext {
  /// Chat-row long-press (stock1, 4): the row lifts like a message, over the
  /// same blur and scrim, with the long-press menu's surface below it. Pin,
  /// Mute, Mark as read or unread and Archive, with More holding the rest:
  /// Low, and for a person, Combine and Split (#111).
  Future<ChatAction?> showChatMenu({
    required ThreadRow row,
    required Widget lifted,
    required Rect from,
    required bool canArchive,
    bool canCombine = false,
  }) => showGeneralDialog<ChatAction>(
    context: this,
    barrierDismissible: true,
    barrierLabel: "Close chat menu",
    barrierColor: Colors.transparent,
    transitionDuration: this.motion,
    pageBuilder: (c, _, _) => _ChatMenu(
      row: row,
      lifted: lifted,
      from: from,
      canArchive: canArchive,
      canCombine: canCombine,
    ),
    transitionBuilder: (c, a, _, child) =>
        FadeTransition(opacity: a, child: child),
  );
}

class _ChatMenu extends StatefulWidget {
  const new({
    required this.row,
    required this.lifted,
    required this.from,
    required this.canArchive,
    required this.canCombine,
  });
  final ThreadRow row;
  final Widget lifted;
  final Rect from;
  final bool canArchive;
  final bool canCombine;

  @override
  State<_ChatMenu> createState() => _ChatMenuState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<ThreadRow>("row", row))
      ..add(DiagnosticsProperty<Rect>("from", from))
      ..add(DiagnosticsProperty<bool>("canArchive", canArchive))
      ..add(DiagnosticsProperty<bool>("canCombine", canCombine));
  }
}

class _ChatMenuState extends State<_ChatMenu> {
  bool more = false;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final size = MediaQuery.sizeOf(c);
    final r = widget.row;
    void pick(ChatAction a) => Navigator.pop(c, a);
    final rows = <Widget>[
      MenuRow(
        r.pinned ? Symbols.keep_off_rounded : Symbols.keep_rounded,
        r.pinned ? "Unpin" : "Pin",
        () => pick(ChatAction.pin),
      ),
      MenuRow(
        r.muted
            ? Symbols.notifications_rounded
            : Symbols.notifications_off_rounded,
        r.muted ? "Unmute" : "Mute",
        () => pick(ChatAction.mute),
      ),
      MenuRow(
        r.unread > 0
            ? Symbols.mark_chat_read_rounded
            : Symbols.mark_chat_unread_rounded,
        r.unread > 0 ? "Mark as read" : "Mark as unread",
        () => pick(ChatAction.read),
      ),
      MenuRow(
        Symbols.archive_rounded,
        r.folder == Folder.archive ? "Unarchive" : "Archive",
        widget.canArchive ? () => pick(ChatAction.archive) : null,
      ),
      MenuRow(
        Symbols.more_horiz_rounded,
        "More",
        () => setState(() => more = !more),
        trailing: more
            ? Symbols.expand_less_rounded
            : Symbols.expand_more_rounded,
      ),
      if (more) ...[
        Container(
          height: 1,
          margin: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          color: s.outlineVariant,
        ),
        MenuRow(
          Symbols.low_priority_rounded,
          r.folder == Folder.low ? "Move out of Low" : "Move to Low",
          () => pick(ChatAction.low),
        ),
        if (widget.canCombine)
          MenuRow(
            Symbols.person_add_rounded,
            "Combine with…",
            () => pick(ChatAction.combine),
          ),
        if (widget.canCombine && r.contact.routes.length > 1)
          MenuRow(
            Symbols.call_split_rounded,
            "Split",
            () => pick(ChatAction.split),
          ),
      ],
    ];
    const shadow = [
      BoxShadow(color: Color(0x59000000), blurRadius: 6, offset: Offset(0, 2)),
    ];
    final menu = 12.0 + rows.length * 44 + (more ? 9 - 44 : 0);
    final height = widget.from.height + 8 + menu;
    final top = widget.from.top
        .clamp(16.0, math.max(16.0, size.height - height - 16))
        .toDouble();
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            onTap: () => Navigator.pop(c),
            child: BackdropFilter(
              filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
              child: const ColoredBox(color: Color(0x73000000)),
            ),
          ),
        ),
        Positioned(
          top: top,
          left: widget.from.left + 8,
          width: widget.from.width - 16,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: s.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: shadow,
                  ),
                  child: SizedBox(
                    height: widget.from.height,
                    child: widget.lifted,
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Container(
                    width: 220,
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: s.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(24),
                      boxShadow: shadow,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: rows,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<bool>("more", more));
  }
}
