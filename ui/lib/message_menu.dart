import "dart:async";
import "dart:math" as math;
import "dart:ui" show ImageFilter;

import "package:flutter/services.dart";

import "html_body.dart";
import "select_text.dart";
import "style.dart";

/// What the long-press menu returns: a reaction key or one of its actions.
sealed class MessageChoice;

final class ReactWith extends MessageChoice {
  new(this.key);
  final String key;
}

enum MessageAction implements MessageChoice {
  reply,
  edit,
  copy,
  delete,

  /// Hide someone else's message on this account only.
  hide,
  moreReactions,

  /// Hold Copy on a long message: open the full-screen Select text view.
  selectLong,
}

/// The locked long-press mock (longpress3): six quick reactions in a pill,
/// the lifted bubble, and a 220 dp menu, over the chat blurred under a scrim.
const quickReactions = ["❤️", "😂", "👍", "😮", "😢", "🙏"];

/// A text bubble as the mocks draw it, for the long-press lift and the
/// confirm dialog. Yours is primaryContainer, theirs surfaceContainerHigh.
class PlainBubble extends StatelessWidget {
  const new(
    this.text, {
    required this.own,
    this.html,
    this.shadow = false,
    super.key,
  });
  final String text;
  final bool own;

  /// The message's HTML, drawn as in the timeline (#29).
  final String? html;
  final bool shadow;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final style = bubbleText(own ? s.onPrimaryContainer : s.onSurface);
    final rich = html == null
        ? null
        : htmlSpan(html!, style, link: own ? s.onPrimaryContainer : s.primary);
    return Container(
      constraints: const BoxConstraints(maxWidth: 480),
      padding: bubblePadding,
      decoration: BoxDecoration(
        color: own ? s.primaryContainer : s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
        boxShadow: shadow
            ? const [
                BoxShadow(
                  color: Color(0x73000000),
                  blurRadius: 14,
                  offset: Offset(0, 4),
                ),
              ]
            : null,
      ),
      child: rich == null ? Text(text, style: style) : Text.rich(rich),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<String>("text", text))
      ..add(DiagnosticsProperty<bool>("own", own))
      ..add(DiagnosticsProperty<String?>("html", html))
      ..add(DiagnosticsProperty<bool>("shadow", shadow));
  }
}

Future<MessageChoice?> showMessageMenu(
  BuildContext context, {
  required Event event,
  required bool own,
  required Rect from,

  /// The network takes reactions; without, the reaction bar is left out (#35).
  bool reactions = true,
}) => showGeneralDialog<MessageChoice>(
  context: context,
  barrierDismissible: true,
  barrierLabel: "Close message menu",
  barrierColor: Colors.transparent,
  transitionDuration: motion(context),
  pageBuilder: (c, _, _) =>
      _MessageMenu(event: event, own: own, from: from, reactions: reactions),
  transitionBuilder: (c, a, _, child) =>
      FadeTransition(opacity: a, child: child),
);

class _MessageMenu extends StatefulWidget {
  const new({
    required this.event,
    required this.own,
    required this.from,
    required this.reactions,
  });
  final Event event;
  final bool own;
  final Rect from;
  final bool reactions;

  @override
  State<_MessageMenu> createState() => _MessageMenuState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Event>("event", event))
      ..add(DiagnosticsProperty<bool>("own", own))
      ..add(DiagnosticsProperty<Rect>("from", from))
      ..add(DiagnosticsProperty<bool>("reactions", reactions));
  }
}

class _MessageMenuState extends State<_MessageMenu> {
  bool more = false;

  /// Copy confirms on its own row, then the menu closes (no toasts).
  bool copied = false;

  /// Hold Copy on a short message: select in place (smartcopy2, 2).
  TextEditingController? select;

  @override
  void dispose() {
    select?.dispose();
    super.dispose();
  }

  Future<void> copyAll() async {
    await Clipboard.setData(ClipboardData(text: widget.event.body));
    if (!mounted) return;
    setState(() => copied = true);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (mounted) Navigator.pop(context, MessageAction.copy);
  }

  void hold() {
    final body = widget.event.body;
    if (isLong(body)) return Navigator.pop(context, MessageAction.selectLong);
    setState(
      () => select = TextEditingController(text: body)
        ..selection = TextSelection(baseOffset: 0, extentOffset: body.length),
    );
  }

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final size = MediaQuery.sizeOf(c);
    final own = widget.own;
    void pick(MessageChoice v) => Navigator.pop(c, v);

    final rows = <Widget>[
      MenuRow(Symbols.reply_rounded, "Reply", () => pick(MessageAction.reply)),
      if (own)
        MenuRow(Symbols.edit_rounded, "Edit", () => pick(MessageAction.edit)),
      if (copied)
        MenuRow(Symbols.check_rounded, "Copied", () {}, done: true)
      else
        MenuRow(
          Symbols.content_copy_rounded,
          "Copy",
          () => unawaited(copyAll()),
          onHold: hold,
        ),
      if (own)
        MenuRow(
          Symbols.delete_rounded,
          "Delete",
          () => pick(MessageAction.delete),
          danger: true,
        )
      else
        MenuRow(
          Symbols.delete_rounded,
          "Delete for me",
          () => pick(MessageAction.hide),
          danger: true,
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
        const MenuRow(Symbols.forward_rounded, "Forward", null),
        const MenuRow(Symbols.push_pin_rounded, "Pin", null),
        const MenuRow(Symbols.check_circle_rounded, "Select", null),
        const MenuRow(Symbols.info_rounded, "Info", null),
      ],
    ];
    const pill = [
      BoxShadow(color: Color(0x59000000), blurRadius: 6, offset: Offset(0, 2)),
    ];
    final group = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: own
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      spacing: 8,
      children: [
        if (select case final sel?)
          SelectPill(sel, onDone: () => Navigator.pop(c))
        else if (widget.reactions)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            decoration: BoxDecoration(
              color: s.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(28),
              boxShadow: pill,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 2,
              children: [
                for (final r in quickReactions)
                  _Cell(
                    label: "React $r",
                    onTap: () => pick(ReactWith(r)),
                    child: Text(
                      r,
                      style: const TextStyle(
                        fontFamily: emojiFamily,
                        fontSize: 24,
                        height: 1,
                      ),
                    ),
                  ),
                // Opens the emoji panel (stock1, 3) to react with any emoji.
                _Cell(
                  label: "More reactions",
                  onTap: () => pick(MessageAction.moreReactions),
                  child: Icon(
                    Symbols.add_reaction_rounded,
                    size: 22,
                    color: s.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        if (select case final sel?) ...[
          SelectBubble(sel, own: own),
          Chips(widget.event.body, onDone: () => Navigator.pop(c)),
        ] else ...[
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: math.max(widget.from.width, 120),
            ),
            child: PlainBubble(
              widget.event.body,
              own: own,
              html: widget.event.html,
              shadow: true,
            ),
          ),
          Container(
            width: 220,
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: s.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(24),
              boxShadow: pill,
            ),
            child: Column(mainAxisSize: MainAxisSize.min, children: rows),
          ),
        ],
      ],
    );

    // Lift the bubble from where it sat: the reaction bar above, the menu
    // below, clamped so the whole group stays on screen.
    final menu = 12.0 + rows.length * 44 + (more ? 9 - 44 : 0);
    final bar = select != null || widget.reactions ? 48 + 8 : 0;
    final height = bar + widget.from.height + 8 + menu;
    final top = (widget.from.top - bar)
        .clamp(
          16.0,
          math.max(16.0, size.height - height - 16),
        )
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
          left: own ? null : widget.from.left,
          right: own ? size.width - widget.from.right : null,
          child: Material(type: MaterialType.transparency, child: group),
        ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("more", more))
      ..add(DiagnosticsProperty<bool>("copied", copied))
      ..add(DiagnosticsProperty<TextEditingController?>("select", select));
  }
}

class _Cell extends StatelessWidget {
  const new({required this.label, required this.child, this.onTap});
  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) => Tooltip(
    message: label,
    child: InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: SizedBox.square(dimension: 40, child: Center(child: child)),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<String>("label", label))
      ..add(DiagnosticsProperty<Widget>("child", child))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap));
  }
}

class MenuRow extends StatelessWidget {
  const new(
    this.icon,
    this.label,
    this.onTap, {
    this.trailing,
    this.danger = false,
    this.done = false,
    this.onHold,
    super.key,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final IconData? trailing;
  final bool danger;
  final bool done;
  final VoidCallback? onHold;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final fg = danger
        ? s.error
        : done
        ? s.onPrimaryContainer
        : s.onSurface;
    // Rows without a wired action yet stay visible, at disabled opacity.
    return Opacity(
      opacity: onTap == null ? .38 : 1,
      child: InkWell(
        onTap: onTap,
        onLongPress: onHold,
        borderRadius: BorderRadius.circular(18),
        child: Ink(
          height: 44,
          decoration: BoxDecoration(
            color: done ? s.primaryContainer : null,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              spacing: 14,
              children: [
                Icon(
                  icon,
                  size: 22,
                  color: danger
                      ? s.error
                      : done
                      ? s.onPrimaryContainer
                      : s.onSurfaceVariant,
                ),
                Expanded(
                  child: Text(
                    label,
                    style: type(
                      14,
                      FontWeight.w400,
                      fg,
                    ).copyWith(height: 20 / 14),
                  ),
                ),
                if (trailing != null)
                  Icon(trailing, size: 20, color: s.onSurfaceVariant),
              ],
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
      ..add(DiagnosticsProperty<IconData>("icon", icon))
      ..add(DiagnosticsProperty<String>("label", label))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap))
      ..add(DiagnosticsProperty<IconData?>("trailing", trailing))
      ..add(DiagnosticsProperty<bool>("danger", danger))
      ..add(DiagnosticsProperty<bool>("done", done))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onHold", onHold));
  }
}
