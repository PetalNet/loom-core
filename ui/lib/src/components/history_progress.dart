import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";

import "../../style.dart";

/// Reports explicit history recovery; opening the inbox never paginates rooms.
class HistoryProgress extends HookWidget {
  const new(this.session, {super.key});
  final LoomSession session;

  @override
  Widget build(BuildContext c) {
    final s = session;
    final history = useStream(
      useMemoized(
        () => Stream.periodic(
          const Duration(seconds: 1),
          (_) => s.historyProgress(),
        ),
        [s],
      ),
    ).data;
    if (history == null || history.length != 2) return const SizedBox.shrink();
    final done = history[0];
    final total = history[1];
    final label = "Decrypting history… $done of $total chats";
    if (total == 0 || done >= total) return const SizedBox.shrink();
    final cs = Theme.of(c).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Text(label, style: type(12, FontWeight.w500, cs.onSurfaceVariant)),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: done / total,
              minHeight: 3,
              backgroundColor: cs.surfaceContainerHigh,
            ),
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}
