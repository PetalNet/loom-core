import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

import "../app/theme.dart";

/// Empty state (stock3, 10): a 96 dp tonal circle with an icon, a title
/// saying what the screen is, and one line saying how to fill it.
class EmptyState extends StatelessWidget {
  const new(this.icon, this.title, this.line, {super.key});
  final IconData icon;
  final String title;
  final String line;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  color: s.surfaceContainerHigh,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 40, color: s.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              Text(
                title,
                textAlign: TextAlign.center,
                style: type(22, FontWeight.w500, s.onSurface),
              ),
              const SizedBox(height: 10),
              Text(
                line,
                textAlign: TextAlign.center,
                style: type(
                  14,
                  FontWeight.w400,
                  s.onSurfaceVariant,
                ).copyWith(height: 21 / 14),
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
      ..add(DiagnosticsProperty<IconData>("icon", icon))
      ..add(StringProperty("title", title))
      ..add(StringProperty("line", line));
  }
}
