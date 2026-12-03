import "dart:async";
import "dart:math" as math;

import "package:flutter/services.dart";

import "style.dart";

/// Smart copy (smartcopy2). Hold Copy selects text: short messages in place
/// with a Copy / All / Search pill above, long ones in a full-screen view.
/// Detected codes, links and phone numbers are one-tap chips.
bool isLong(String body) =>
    body.length > 240 || "\n".allMatches(body).length > 5;

enum Detected {
  code(Symbols.pin_rounded),
  link(Symbols.link_rounded),
  phone(Symbols.call_rounded);

  new(this.icon);
  final IconData icon;
}

final _phone = RegExp(
  r"(?:\+\d{1,3}[\s.-]?)?(?:\(\d{3}\)\s?|\b\d{3}[\s.-])\d{3}[\s.-]\d{4}\b",
);
final _link = RegExp(
  r"\b(?:https?://)?(?:[a-z0-9-]+\.)+[a-z]{2,}(?:/[^\s,;)]*)?",
  caseSensitive: false,
);
final _code = RegExp(r"(?<![\d(-])\b\d{4,8}\b(?![\d)-])");

/// Codes, links and phone numbers in [text], each once, in that order.
List<(Detected, String)> detect(String text) {
  final phones = _phone.allMatches(text).toList();
  bool inPhone(Match m) =>
      phones.any((p) => m.start >= p.start && m.end <= p.end);
  final found = <(Detected, String)>[
    for (final m in _code.allMatches(text))
      if (!inPhone(m)) (Detected.code, m[0]!),
    for (final m in _link.allMatches(text))
      if (!m[0]!.contains("@"))
        (Detected.link, m[0]!.replaceFirst(RegExp(r"[.]$"), "")),
    for (final m in phones) (Detected.phone, m[0]!.trim()),
  ];
  return {for (final f in found) f.$2: f}.values.toList();
}

Future<void> _copySelection(TextEditingController t) {
  final sel = t.selection;
  final text = sel.isValid && !sel.isCollapsed
      ? sel.textInside(t.text)
      : t.text;
  return Clipboard.setData(ClipboardData(text: text));
}

/// The bubble, selectable in place, sized to its text like a bubble.
class SelectBubble extends StatelessWidget {
  const new(this.text, {required this.own, super.key});
  final TextEditingController text;
  final bool own;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final style = type(
      15,
      FontWeight.w400,
      own ? s.onPrimaryContainer : s.onSurface,
    ).copyWith(height: 20 / 15);
    final cap = math.min(480, MediaQuery.sizeOf(c).width - 32) - 26;
    final width =
        (TextPainter(
          text: TextSpan(text: text.text, style: style),
          textDirection: TextDirection.ltr,
          textScaler: MediaQuery.textScalerOf(c),
        )..layout(maxWidth: cap.toDouble())).width.ceilToDouble() +
        2;
    return Container(
      width: width + 26,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
      decoration: BoxDecoration(
        color: own ? s.primaryContainer : s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(20),
      ),
      child: _Selectable(text, style: style),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<TextEditingController>("text", text))
      ..add(DiagnosticsProperty<bool>("own", own));
  }
}

class _Selectable extends StatelessWidget {
  const new(this.text, {required this.style});
  final TextEditingController text;
  final TextStyle style;

  @override
  Widget build(BuildContext c) => TextField(
    controller: text,
    readOnly: true,
    autofocus: true,
    showCursor: false,
    maxLines: null,
    style: style,
    // Our own pill replaces the stock selection toolbar.
    contextMenuBuilder: (_, _) => const SizedBox.shrink(),
    decoration: const InputDecoration(
      isCollapsed: true,
      filled: false,
      border: InputBorder.none,
      enabledBorder: InputBorder.none,
      focusedBorder: InputBorder.none,
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<TextEditingController>("text", text))
      ..add(DiagnosticsProperty<TextStyle>("style", style));
  }
}

/// Copy / All / Search, in the menu's surface and the bottom-bar pill style.
class SelectPill extends StatefulWidget {
  const new(this.text, {required this.onDone, super.key});
  final TextEditingController text;
  final VoidCallback onDone;

  @override
  State<SelectPill> createState() => _SelectPillState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<TextEditingController>("text", text))
      ..add(ObjectFlagProperty<VoidCallback>.has("onDone", onDone));
  }
}

class _SelectPillState extends State<SelectPill> {
  bool copied = false;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    Widget item(
      IconData icon,
      String label,
      VoidCallback? onTap, {
      bool lead = false,
    }) => Opacity(
      opacity: onTap == null ? .38 : 1,
      child: Material(
        color: lead ? s.primaryContainer : Colors.transparent,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: SizedBox(
              height: 40,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(
                    icon,
                    size: 20,
                    color: lead ? s.onPrimaryContainer : s.onSurfaceVariant,
                  ),
                  Text(
                    label,
                    style: type(
                      14,
                      FontWeight.w500,
                      lead ? s.onPrimaryContainer : s.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: s.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(24),
        boxShadow: const [
          BoxShadow(
            color: Color(0x59000000),
            blurRadius: 6,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(
            copied ? Symbols.check_rounded : Symbols.content_copy_rounded,
            copied ? "Copied" : "Copy",
            lead: true,
            () async {
              await _copySelection(widget.text);
              if (!mounted) return;
              setState(() => copied = true);
              await Future<void>.delayed(const Duration(milliseconds: 700));
              widget.onDone();
            },
          ),
          item(Symbols.select_all_rounded, "All", () {
            widget.text.selection = TextSelection(
              baseOffset: 0,
              extentOffset: widget.text.text.length,
            );
          }),
          // Search has no destination yet.
          item(Symbols.search_rounded, "Search", null),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<bool>("copied", copied));
  }
}

/// One-tap chips for what [detect] finds; a tap copies it.
class Chips extends StatefulWidget {
  const new(
    this.body, {
    required this.onDone,
    this.scroll = false,
    super.key,
  });
  final String body;
  final VoidCallback onDone;

  /// One scrolling row (full-screen view) instead of wrapping.
  final bool scroll;

  @override
  State<Chips> createState() => _ChipsState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<String>("body", body))
      ..add(ObjectFlagProperty<VoidCallback>.has("onDone", onDone))
      ..add(DiagnosticsProperty<bool>("scroll", scroll));
  }
}

class _ChipsState extends State<Chips> {
  String? copied;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final chips = [
      for (final (kind, value) in detect(widget.body))
        Material(
          color: s.surfaceContainerHigh,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () async {
              await Clipboard.setData(ClipboardData(text: value));
              if (!mounted) return;
              setState(() => copied = value);
              await Future<void>.delayed(const Duration(milliseconds: 700));
              widget.onDone();
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: SizedBox(
                height: 32,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    Icon(
                      copied == value ? Symbols.check_rounded : kind.icon,
                      size: 16,
                      color: s.onSurfaceVariant,
                    ),
                    Text(
                      copied == value ? "Copied" : value,
                      style: type(13, FontWeight.w400, s.onSurface),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
    ];
    if (chips.isEmpty) return const SizedBox.shrink();
    if (widget.scroll) {
      return SizedBox(
        height: 32,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          itemCount: chips.length,
          separatorBuilder: (_, _) => const SizedBox(width: 8),
          itemBuilder: (_, i) => chips[i],
        ),
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Wrap(spacing: 8, runSpacing: 8, children: chips),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<String?>("copied", copied));
  }
}

/// Hold Copy on a long message: full-screen at reading size (smartcopy2, 3).
class SelectTextPage extends StatefulWidget {
  const new({
    required this.body,
    required this.sender,
    required this.time,
    super.key,
  });
  final String body;
  final String sender;
  final DateTime time;

  @override
  State<SelectTextPage> createState() => _SelectTextPageState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<String>("body", body))
      ..add(DiagnosticsProperty<String>("sender", sender))
      ..add(DiagnosticsProperty<DateTime>("time", time));
  }
}

class _SelectTextPageState extends State<SelectTextPage> {
  late final text = TextEditingController(text: widget.body);

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<TextEditingController>("text", text));
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    void close() => Navigator.pop(c);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: "Close",
          onPressed: close,
          icon: const Icon(Symbols.close_rounded),
        ),
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Select text", style: type(18, FontWeight.w500, s.onSurface)),
            Text(
              "${widget.sender} · ${clock(widget.time)}",
              style: type(12, FontWeight.w400, s.onSurfaceVariant),
            ),
          ],
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: _Selectable(
                      text,
                      style: type(
                        17,
                        FontWeight.w400,
                        s.onSurface,
                      ).copyWith(height: 26 / 17),
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Chips(widget.body, onDone: close, scroll: true),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: SelectPill(text, onDone: close),
            ),
          ],
        ),
      ),
    );
  }
}
