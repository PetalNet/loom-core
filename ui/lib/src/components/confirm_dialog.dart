import "dart:async";
import "package:material_ui/material_ui.dart";

import "../app/theme.dart";
import "../features/session/domain/session.dart";
import "network_mark.dart";

extension ConfirmDialog on BuildContext {
  /// The locked confirm dialog (confirm2, L1): a 28 dp card centred over a
  /// scrim with a Loom-type title, the thing being acted on, an optional
  /// network line, and pill buttons like the composer's. Returns true only
  /// on the action button. A [destructive] action, such as Delete, takes the
  /// error colour; others, such as sending a location, the primary tonal pill.
  Future<bool> confirm({
    required String title,
    required String action,
    IconData? icon,
    Widget? subject,
    Network? network,
    String? note,
    bool destructive = true,
  }) async =>
      await showDialog<bool>(
        context: this,
        barrierColor: const Color(0x8c000000),
        builder: (c) {
          final s = Theme.of(c).colorScheme;
          Widget pill(
            String label,
            Color bg,
            Color fg,
            bool value, [
            IconData? i,
          ]) => Expanded(
            child: Material(
              color: bg,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => Navigator.pop(c, value),
                child: SizedBox(
                  height: 48,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    spacing: 6,
                    children: [
                      if (i != null) Icon(i, size: 20, color: fg),
                      Text(label, style: type(15, FontWeight.w600, fg)),
                    ],
                  ),
                ),
              ),
            ),
          );
          return Dialog(
            backgroundColor: s.surfaceContainerHigh,
            insetPadding: const EdgeInsets.symmetric(horizontal: 24),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(28),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      title,
                      style: type(
                        22,
                        FontWeight.w600,
                        s.onSurface,
                      ).copyWith(height: 28 / 22),
                    ),
                    if (subject != null) ...[const SizedBox(height: 14), subject],
                    if (note != null) ...[
                      const SizedBox(height: 14),
                      Row(
                        spacing: 8,
                        children: [
                          if (network != null) Mark(network, size: 16),
                          Expanded(
                            child: Text(
                              note,
                              style: type(
                                13.5,
                                FontWeight.w400,
                                s.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 20),
                    Row(
                      spacing: 8,
                      children: [
                        pill("Cancel", s.surfaceContainer, s.onSurface, false),
                        if (destructive)
                          pill(action, s.error, s.onError, true, icon)
                        else
                          pill(
                            action,
                            s.primaryContainer,
                            s.onPrimaryContainer,
                            true,
                            icon,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ) ??
      false;
}

// Until #291 lands, conversation.dart calls this form; #296 step 10.6
// removes it.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String action,
  IconData? icon,
  Widget? subject,
  Network? network,
  String? note,
  bool destructive = true,
}) => context.confirm(
  title: title,
  action: action,
  icon: icon,
  subject: subject,
  network: network,
  note: note,
  destructive: destructive,
);
