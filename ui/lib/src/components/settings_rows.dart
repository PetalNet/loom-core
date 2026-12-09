import "package:flutter/foundation.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "../app/theme.dart";

/// Settings (stock3, 9): an accent header over a grouped tonal card with
/// 24 dp corners; rows split by hairlines. No stock ListTile look.
class SettingsGroup extends StatelessWidget {
  const new(this.title, this.rows, {super.key});
  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(title, style: type(13, FontWeight.w600, s.primary)),
          ),
          // The card is the Material the rows' ink paints on, so hover and
          // press layers clip to its 24 dp corners, top and bottom rows
          // included.
          Material(
            color: s.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, r) in rows.indexed) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: s.outlineVariant.withValues(alpha: .5),
                    ),
                  r,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("title", title))
      ..add(IterableProperty<Widget>("rows", rows));
  }
}

/// One row in a [SettingsGroup]: title, optional detail line, and a trailing
/// switch or chevron. A switch row toggles from anywhere on the row.
class SettingsRow extends StatelessWidget {
  const new(
    this.title, {
    this.detail,
    this.leading,
    this.value,
    this.onChanged,
    this.onTap,
    super.key,
  });
  final String title;
  final String? detail;
  final Widget? leading;
  final bool? value;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final v = value;
    return InkWell(
      onTap: v != null && onChanged != null ? () => onChanged!(!v) : onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            spacing: 14,
            children: [
              ?leading,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: type(15, FontWeight.w400, s.onSurface)),
                    if (detail case final d?)
                      Text(
                        d,
                        style: type(12.5, FontWeight.w400, s.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
              if (v != null)
                Switch(value: v, onChanged: onChanged)
              else if (onTap != null)
                Icon(
                  Symbols.chevron_right_rounded,
                  size: 20,
                  color: s.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("title", title))
      ..add(StringProperty("detail", detail))
      ..add(FlagProperty("value", value: value, ifTrue: "on"))
      ..add(ObjectFlagProperty<ValueChanged<bool>?>.has("onChanged", onChanged))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap));
  }
}
