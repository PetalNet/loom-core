import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "conversation.dart";
import "inbox.dart";
import "providers.dart";
import "style.dart";

/// M3's expanded width class: from here on the inbox and the conversation sit
/// side by side. Narrower windows (phones, or a desktop browser resized narrow
/// for testing) get the phone UI.
const wide = 840.0;
bool isWide(BuildContext c) => MediaQuery.sizeOf(c).width >= wide;

/// Desktop and web layout D (locked 12-02 20:40): a tonal sidebar, square and
/// flush to the window edges, holding the phone inbox; the conversation flat
/// on the window background. The sidebar starts at 384 dp and drags between
/// 320 and 560 dp.
class Shell extends HookConsumerWidget {
  const new({required this.session, super.key});
  final LoomSession session;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = useState<double>(384);
    final sidebarNav = useMemoized(GlobalKey<NavigatorState>.new);
    final expanded = isWide(context);
    final self = ModalRoute.of(context);
    // Widening the window folds pages the phone UI pushed above the shell back
    // into it: the open chat is already the selection, so it shows in the pane.
    useEffect(() {
      if (expanded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) {
            Navigator.of(context).popUntil((r) => r == self || r.isFirst);
          }
        });
      }
      return null;
    }, [expanded]);
    if (!expanded) return Inbox(session: session);
    final base = Theme.of(context);
    final tonal = base.colorScheme.surfaceContainerLow;
    final selected = ref.watch(selectedChatProvider);
    final person = selected == null
        ? null
        : ref
              .watch(contactsProvider(session))
              .where((p) => p.id == selected.personId)
              .firstOrNull;
    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: width.value,
            child: Theme(
              data: base.copyWith(
                scaffoldBackgroundColor: tonal,
                appBarTheme: base.appBarTheme.copyWith(backgroundColor: tonal),
              ),
              child: ColoredBox(
                color: tonal,
                child: NavigatorPopHandler(
                  onPopWithResult: (_) => sidebarNav.currentState?.maybePop(),
                  child: Navigator(
                    key: sidebarNav,
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => Inbox(session: session),
                    ),
                  ),
                ),
              ),
            ),
          ),
          MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onHorizontalDragUpdate: (d) => width.value =
                  (width.value + d.delta.dx).clamp(320, 560).toDouble(),
              child: const SizedBox(width: 6),
            ),
          ),
          Expanded(
            child: person == null
                ? Center(
                    child: Text(
                      "Pick a conversation",
                      style: type(15, FontWeight.w400, muted(context)),
                    ),
                  )
                : Navigator(
                    key: ValueKey(selected),
                    onGenerateRoute: (_) => MaterialPageRoute<void>(
                      builder: (_) => Conversation(
                        session: session,
                        person: person,
                        initialRoom: selected?.roomId,
                        tick: ref.read(preferencesProvider.notifier).tick,
                      ),
                    ),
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
