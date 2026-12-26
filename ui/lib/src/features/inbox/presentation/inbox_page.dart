// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";
import "dart:collection";
import "dart:math" as math;

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/foundation.dart"
    show
        DiagnosticPropertiesBuilder,
        DiagnosticsProperty,
        DoubleProperty,
        EnumProperty,
        FlagProperty,
        IntProperty,
        IterableProperty,
        ObjectFlagProperty,
        StringProperty,
        mapEquals;
import "package:flutter/gestures.dart"
    show PointerDeviceKind, VelocityTracker, kLongPressTimeout, kTouchSlop;
import "package:flutter/physics.dart";
import "package:flutter/rendering.dart"
    show SliverConstraints, SliverGridGeometry, SliverGridLayout;
import "package:flutter/scheduler.dart" show SchedulerBinding;
import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";
import "package:riverpod_annotation/experimental/scope.dart";

import "../../../app/build_info.dart";
import "../../../app/screens.dart";
import "../../../app/shell.dart";
import "../../../app/theme.dart";
import "../../../components/ago.dart";
import "../../../components/avatar.dart";
import "../../../components/chats_pending.dart";
import "../../../components/confirm_dialog.dart";
import "../../../components/context_menu.dart";
import "../../../components/empty_state.dart";
import "../../../components/history_progress.dart";
import "../../../components/identity.dart";
import "../../../components/network_mark.dart";
import "../../../components/photo.dart";
import "../../../components/preview_label.dart";
import "../../../components/scroll_edge_fade.dart";
import "../../../components/search_text.dart";
import "../../../components/section.dart";
import "../../../components/side_scroll.dart";
import "../../../components/touch_hold.dart";
import "../../../components/unfold.dart";
import "../../../components/unread_dot.dart";
import "../../../shared/browser_menu.dart";
import "../../conversation/domain/verification_code.dart";
import "../../conversation/presentation/body_text.dart";
import "../../conversation/presentation/code_view.dart";
import "../../conversation/presentation/invite_view.dart" show InviteMark;
import "../../conversation/presentation/message_parts.dart" show QuoteThumb;
import "../../conversation/presentation/open_chat.dart";
import "../../ghost/ghost_ui.dart";
import "../../networks/registry.dart";
import "../../people/application/address_book.dart";
import "../../people/application/people.dart";
import "../../people/domain/people_book.dart" show placedByLoom;
import "../../people/presentation/contact_profile.dart";
import "../../people/presentation/directory_page.dart";
import "../../session/application/account.dart";
import "../../session/domain/session.dart";
import "../../settings/application/control.dart";
import "../../settings/application/preferences.dart";
import "../../settings/presentation/chat_preferences.dart";
import "../../settings/presentation/open_settings.dart";
import "../application/channels_notice.dart";
import "../application/inbox_actions.dart";
import "../application/inbox_rows.dart";
import "../application/inbox_view.dart";
import "../application/room_reads.dart";
import "carried.dart";
import "chat_menu.dart";
import "fade_swap.dart";
import "moving_rows.dart";
import "pin_drag.dart";
import "swipe_row.dart";
import "view_switcher.dart";

part "channels_view.dart";
part "inbox_list.dart";
part "pin_board.dart";
part "pull_search.dart";
part "rail.dart";
part "tab_motion.dart";

/// A pin's short label: a person's first name, but a whole group name
/// ("diddyblud, 26096" must not become "diddyblud,").
/// A pin tile's label, as Beeper's pins row has it: a DM shows its
/// person's first name ("Theo" for "Theo Ellis", even when the room's
/// computed name lists a bridge user after a comma); a group or a named
/// room ("Notes to self") shows its whole name. The chat list and header
/// keep the full name.
String pinLabel(String name, {required bool direct}) {
  final String n = name.trim();
  if (!direct) return n;
  final String first = n.split(",").first.trim().split(RegExp(r"\s+")).first;
  return first.length < 2 ? n : first;
}

class Inbox extends StatelessWidget {
  const new({super.key, this.search = false, this.panel = false});
  final bool search;

  /// In the panel beside the rail: the search field and the tabs lead, the
  /// rows are compact, and the rail has the pins and the toolbar's buttons.
  final bool panel;

  @override
  Widget build(BuildContext context) => ProviderScope(
    overrides: [
      inboxStartProvider.overrideWithValue((
        tab: search ? "Search" : "Chats",
        panel: panel,
      )),
    ],
    child: const _InboxPage(),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("search", search))
      ..add(FlagProperty("panel", value: panel, ifTrue: "panel"));
  }
}

/// The inbox inside its scope: the page under the toolbar, and how the two
/// move between tabs. What the page lists is in [_InboxList].
@Dependencies([inboxView, InboxFilters, InboxPicks, InboxActions])
class _InboxPage extends HookConsumerWidget {
  const new();

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final NetworkRegistry registry = ref.watch(
      networkRegistryProvider(session),
    );
    // Rows the first sync left without a preview stay loading until this
    // fill reaches their room (#330); more rooms make it go round again.
    final ISet<String> roomIds = ref.watch(
      roomMapProvider(session).select((rooms) => ISet(rooms.value?.keys)),
    );
    useEffect(() {
      if (roomIds.isNotEmpty) unawaited(registry.fillPreviews(roomIds));
      return null;
    }, [registry, roomIds]);
    // Held here, so a row that scrolls away keeps what it said.
    ref.listen(inboxActionsProvider, (_, _) {});
    final ({bool home, bool panel, bool searching, String tab}) filter = ref
        .watch(
          inboxFiltersProvider.select(
            (f) => (
              tab: f.tab,
              searching: f.searching,
              panel: f.panel,
              home: f.view == ChatsView.recent,
            ),
          ),
        );
    @Dependencies([InboxFilters])
    InboxFilter current() => ref.read(inboxFiltersProvider);
    final bool picking = ref.watch(
      inboxPicksProvider.select((picks) => picks.isNotEmpty),
    );
    final ScrollController scroll = useScrollController();
    final FocusNode field = useFocusNode();
    // The bar's marker, and the page that goes with it.
    final AnimationController position = useAnimationController(
      lowerBound: double.negativeInfinity,
      upperBound: double.infinity,
      initialValue: _Toolbar.tabs.indexOf(filter.tab).toDouble(),
    );
    final AnimationController reveal = useAnimationController(initialValue: 1);
    final _TabMotion tabs = useMemoized(() => _TabMotion(position, reveal));
    useEffect(() => tabs.dispose, const []);
    // Pulling the page down opens Search, and closes it again.
    final AnimationController pullAt = useAnimationController(
      lowerBound: double.negativeInfinity,
      upperBound: double.infinity,
    );
    final _SearchPull pull = useMemoized(() => _SearchPull(pullAt));
    useEffect(() => pull.dispose, const []);
    // One change of page at a time: a pull, or Back from Search, has it until
    // it lands. Enter and a finger already on the bar get past what stops taps.
    bool busy() => pull.settling || !pull.resting;
    // The window to go back to from Search, and the view it showed.
    final ObjectRef<String> window = useRef("Chats");
    final ObjectRef<ChatsView> view = useRef(ChatsView.recent);
    // The view Chats comes back in: a finger that returns to where it started
    // finds what was there.
    final ObjectRef<ChatsView?> kept = useRef(null);
    // Swaps the page. Only ever called while nothing shows.
    @Dependencies([InboxPicks, InboxFilters])
    void change(String name) {
      ref.read(preferencesProvider.notifier).tick();
      if (scroll.hasClients) scroll.jumpTo(0);
      // The ticks belong to the page that is leaving.
      ref.read(inboxPicksProvider.notifier).clear();
      if (!current().searching) {
        window.value = current().tab;
        view.value = current().view;
      }
      ref.read(inboxFiltersProvider.notifier).go(name);
    }

    tabs
      ..still = c.motion == Duration.zero
      ..shown = (() => _Toolbar.tabs.indexOf(current().tab))
      ..onChange = (tab) {
        change(_Toolbar.tabs[tab]);
        if (current().chats && kept.value != null) {
          ref.read(inboxFiltersProvider.notifier).show(kept.value!);
        }
      }
      // A finger brought Search in without its keyboard. Letting go there
      // opens it.
      ..onHead = (tab) {
        if (_Toolbar.tabs[tab] == "Search" && current().searching) {
          field.requestFocus();
        }
      };

    // Swaps the Chats view the way a tab changes: the list fades out, the
    // view changes while nothing shows, and the new one fades in.
    @Dependencies([InboxPicks, InboxFilters])
    void show(ChatsView view) {
      if (view == current().view) return;
      ref.read(preferencesProvider.notifier).tick();
      final Duration out = c.leaveMotion * reveal.value;
      final Duration enter = c.enterMotion;
      unawaited(() async {
        await reveal.animateTo(0, duration: out, curve: easeLeave);
        if (!c.mounted) return;
        // Another tab may have been picked meanwhile.
        if (current().chats || filter.panel) {
          if (scroll.hasClients) scroll.jumpTo(0);
          ref.read(inboxPicksProvider.notifier).clear();
          ref.read(inboxFiltersProvider.notifier).show(view);
        }
        await reveal.animateTo(1, duration: enter, curve: easeEnter);
      }());
    }

    @Dependencies([InboxFilters])
    void select(String name) {
      if (busy()) return;
      final int tab = _Toolbar.tabs.indexOf(name);
      if (tab != tabs.heading) {
        kept.value = null;
        return tabs.go(tab);
      }
      // The tab you are on rolls its list back to the top (#390).
      if (name != current().tab || !scroll.hasClients) return;
      if (c.motion == Duration.zero) {
        scroll.jumpTo(0);
      } else {
        scroll.animateTo(0, duration: c.springMotion, curve: easeEnter);
      }
    }

    // The arrows walk the rows on screen, in reading order; up from the
    // first is the search field again. Enter opens the row, as a click does.
    void walk({required bool down}) {
      final double? at = primaryFocus?.rect.center.dy;
      if (at == null) return;
      final List<FocusNode> rows = [
        for (final FocusNode n in FocusScope.of(c).traversalDescendants)
          if (n.debugLabel == _rowFocus) n,
      ]..sort((a, b) => a.rect.top.compareTo(b.rect.top));
      final FocusNode? next = down
          ? rows.where((n) => n.rect.center.dy > at + 1).firstOrNull
          : rows.where((n) => n.rect.center.dy < at - 1).lastOrNull;
      if (next == null) {
        if (!down && (filter.searching || filter.panel)) field.requestFocus();
        return;
      }
      next.requestFocus();
      // Clear of the search bar and the floating toolbar.
      final Rect page =
          (c.findRenderObject()! as RenderBox).localToGlobal(Offset.zero) &
          c.size!;
      final bool over = next.rect.top < page.top + 120;
      if (over || next.rect.bottom > page.bottom - 100) {
        Scrollable.ensureVisible(
          next.context!,
          alignment: over ? .25 : .75,
          duration: c.motion,
          curve: Curves.easeOutCubic,
        );
      }
    }

    // The panel's field is always there: it searches while there is something
    // in it, and shows the tab it was over again once there is not.
    @Dependencies([InboxPicks, InboxFilters])
    void find(String query) {
      if (query.isEmpty) {
        change(window.value);
        return;
      }
      if (!current().searching) change("Search");
      ref.read(inboxFiltersProvider.notifier).query(query);
    }

    // Opens or closes Search the way a pull does, at the finger's [speed].
    @Dependencies([InboxFilters])
    void turn({double speed = 0}) {
      final bool open = !current().searching;
      final int to = _Toolbar.tabs.indexOf(open ? "Search" : window.value);
      kept.value = open ? null : view.value;
      if (tabs.still) {
        pull.drop(searching: open);
        return tabs.go(to);
      }
      if (pull.settling) return;
      // The marker is still on its way: it turns back from where it is.
      if (!tabs.resting && pull.resting) return tabs.go(to);
      if (pull.resting) pullAt.value = open ? 0 : 1;
      final ValueChanged<double> onMove = tabs.pull(to);
      unawaited(
        pull
            .settle(
              open ? 1 : 0,
              speed: open ? speed : -speed,
              onMove: onMove,
              onSwap: () {
                if (c.mounted) tabs.onChange(to);
              },
            )
            .whenComplete(tabs.pulled),
      );
    }

    return Scaffold(
      // Back from Search is the window it was opened over. The panel closes
      // from there instead.
      body: PopScope<void>(
        canPop: (filter.panel || !filter.searching) && !picking && filter.home,
        onPopInvokedWithResult: (popped, _) {
          if (popped) return;
          // Back first lets go of the ticked chats.
          if (picking) {
            ref.read(inboxPicksProvider.notifier).clear();
          } else if (filter.panel || !filter.searching) {
            // Back from a view of Chats is Recent.
            show(ChatsView.recent);
          } else {
            turn();
          }
        },
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                walk(down: true),
            const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                walk(down: false),
          },
          child: SafeArea(
            // Rows run on under the system's bars, to the screen's edges.
            top: false,
            bottom: false,
            child: Stack(
              children: [
                Positioned.fill(
                  child: AnimatedBuilder(
                    animation: Listenable.merge([position, reveal]),
                    builder: (_, page) => FadeTransition(
                      opacity: AlwaysStoppedAnimation(tabs.opacity),
                      // A page that does not show takes no taps either.
                      child: IgnorePointer(
                        ignoring: tabs.opacity == 0,
                        child: Transform.translate(
                          offset: Offset(tabs.shift, 0),
                          child: page,
                        ),
                      ),
                    ),
                    child: _PullStage(
                      pull: pull,
                      scroll: scroll,
                      searching: filter.searching,
                      // The panel's search field is always there.
                      enabled: () => tabs.resting && !picking && !filter.panel,
                      haptics: () => ref.read(preferencesProvider).haptics,
                      onRelease: (speed) => turn(speed: speed),
                      child: Column(
                        children: [
                          if (filter.panel) ...[
                            _SearchBar(focus: field, onQuery: find),
                            if (!filter.searching)
                              _PanelTabs(tab: filter.tab, onSelect: change),
                          ] else if (filter.searching)
                            _PullBar(
                              pull: pull,
                              child: _SearchBar(
                                focus: field,
                                autofocus: !tabs.dragging,
                                onQuery: ref
                                    .read(inboxFiltersProvider.notifier)
                                    .query,
                                onBack: turn,
                              ),
                            ),
                          Expanded(
                            child: _PullBody(
                              pull: pull,
                              child: _InboxList(scroll: scroll, onView: show),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                // The toolbar stays put while the page under it changes, so
                // Search is one swipe away and one swipe back (#386).
                Positioned(
                  left: 16,
                  right: 16,
                  bottom: 18 + MediaQuery.paddingOf(c).bottom,
                  child: AnimatedBuilder(
                    animation: pullAt,
                    // One change of page at a time.
                    builder: (_, bar) =>
                        IgnorePointer(ignoring: !pull.resting, child: bar),
                    child: _SelectionBar(
                      child: filter.panel
                          ? const SizedBox(height: 52)
                          : _Toolbar(
                              motion: tabs,
                              onSelect: select,
                              onGrab: () {
                                if (busy()) return;
                                kept.value = current().chats
                                    ? current().view
                                    : null;
                                tabs.grab();
                              },
                              onNewChat: () =>
                                  unawaited(c.openPage<void>(_newChat(c, ref))),
                            ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// New chat, which opens whoever is picked from [c].
Widget _newChat(BuildContext c, WidgetRef ref) => DirectoryPage(
  title: "New chat",
  onOpen: (p, {room}) {
    ref.read(preferencesProvider.notifier).tick();
    openChat(c, p, room: room);
  },
);

/// Contacts (#464): who Loom knows, and a tap opens their profile.
const Widget _contacts = DirectoryPage(title: "Contacts");

/// What the arrow keys look for: a chat row's own focus.
const _rowFocus = "chat row";

/// Between the inbox's edges and the fills inside it, so pins, chat
/// rows and server cards line up.
const _gutter = 12.0;

/// A pinned chat's tile: 120 dp, plus what large text adds to its 13 sp name
/// and 12 sp message. [line] is how much of the message's line it has room
/// for, from 0 in a row without one to 1.
double _pinHeight(BuildContext c, {required double line}) {
  final TextScaler scaler = MediaQuery.textScalerOf(c);
  final double added = scaler.scale(13) - 13 + scaler.scale(12) - 12;
  final double full = 120 + math.max(0, added * type(13).height!);
  return full - (1 - line) * scaler.scale(12) * type(12).height!;
}

/// Where each of [ids] is in its list now, by its row's key ([prefix] and
/// the contact's ID). A list built on demand only moves a row whose place
/// changed when told where it went; otherwise it builds the row again from
/// nothing, and what the row was doing (the swell of its marks when a
/// message arrives unread and lifts it to the top, #99) is lost.
int? Function(Key) _rowIndex(Iterable<String> ids, {String prefix = ""}) {
  Map<String, int>? at;
  return (key) => key is ValueKey<String>
      ? (at ??= {for (final (i, id) in ids.indexed) "$prefix$id": i})[key.value]
      : null;
}

/// Unread count: a 20 dp primary pill (desktop9 rows and grid), taller with
/// large text.
class _Count extends StatelessWidget {
  const new(this.n);
  final int n;

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: ShapeDecoration(
        color: cs.primary,
        shape: const StadiumBorder(),
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Text(
          "$n",
          style: type(12, FontWeight.w700, cs.onPrimary).merge(figures),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(IntProperty("n", n));
  }
}

/// A row's preview as the core knows it: loading until the room's newest
/// message has been looked for, then its text, which is empty in a chat
/// with no messages (#330).
AsyncValue<String> _preview(ThreadRow r, RoomSummary? room) =>
    r.latest.body.trim().isEmpty && !(room?.previewSettled ?? true)
    ? const AsyncLoading()
    : AsyncData(r.latest.body);

/// One chat in the inbox list. It keeps its own hover state, so hovering a
/// row rebuilds that row, not the whole inbox (#287).
class _InboxRow extends HookWidget {
  const new({
    required this.contact,
    required this.roomId,
    required this.time,
    required this.delivery,
    required this.unread,
    required this.preview,
    required this.query,
    required this.failed,
    required this.onTap,
    required this.onMenu,
    required this.actions,
    required this.onAction,
    this.media,
    this.selected = false,
    this.compact = false,
    this.hashTile = false,
    this.ticked = false,
    this.invite = false,
    this.archived = false,
    this.onPick,
  });
  final Contact contact;
  final String roomId;

  /// Whether the chat is ticked for the selection bar (#423).
  final bool ticked;

  /// Ticks or unticks the chat. The photo is its checkbox: a tap there
  /// selects and never opens the chat; the rest of the row still opens it.
  final VoidCallback? onPick;
  final DateTime time;
  final Delivery delivery;
  final int unread;
  final AsyncValue<String> preview;
  final MediaInfo? media;
  final String query;
  final bool failed;
  final bool selected;

  /// A row in a Channels card (#436): 56 dp with a 36 dp leading and no
  /// hero, since the same channel may also be listed under Active now.
  final bool compact;

  /// In a compact row, lead with a tonal # tile in place of the avatar:
  /// the card's header already shows whose channel it is.
  final bool hashTile;

  /// An invite nobody has answered (#242): the name is the sender's full
  /// Matrix ID, wrapped and never cut short, and there is no photo.
  final bool invite;

  /// The chat is archived, so its Archive action takes it back out.
  final bool archived;
  final VoidCallback onTap;

  /// Opens the row menu from [BuildContext]: at a right-click's global
  /// position, or null for a hold, which lifts the row.
  final void Function(BuildContext, Widget lifted, Offset? pointer)? onMenu;

  /// The swipe actions, offered as buttons while a mouse hovers the row.
  final List<SwipeChoice> actions;
  final ValueChanged<SwipeChoice> onAction;

  @override
  Widget build(BuildContext c) {
    final ValueNotifier<bool> hovered = useState(false);
    final ValueNotifier<bool> overPhoto = useState(false);
    final FocusNode focus = useFocusNode(debugLabel: _rowFocus);

    final ColorScheme cs = Theme.of(c).colorScheme;
    // The photo as a checkbox. Both faces sit over the photo and fade with
    // it in place, so nothing moves: the empty box while a mouse is over an
    // unticked photo, the tick once it is chosen.
    Widget pickable(Widget photo, double size, {required bool live}) {
      if (onPick == null) return photo;
      Widget face(Color fill, Color ink, IconData icon, {required bool on}) =>
          AnimatedOpacity(
            opacity: on ? 1 : 0,
            duration: c.motion,
            curve: Curves.easeOutCubic,
            child: AnimatedScale(
              scale: on ? 1 : 0.8,
              duration: c.motion,
              curve: Curves.easeOutCubic,
              child: Container(
                width: size,
                height: size,
                decoration: BoxDecoration(color: fill, shape: BoxShape.circle),
                child: Icon(icon, size: size * 0.55, color: ink),
              ),
            ),
          );
      final stack = Stack(
        alignment: Alignment.center,
        children: [
          photo,
          IgnorePointer(
            child: face(
              cs.surfaceContainerHighest,
              cs.onSurfaceVariant,
              Symbols.check_box_outline_blank_rounded,
              on: live && overPhoto.value && !ticked,
            ),
          ),
          IgnorePointer(
            child: face(
              cs.primary,
              cs.onPrimary,
              Symbols.check_rounded,
              on: ticked,
            ),
          ),
        ],
      );
      if (!live) return stack;
      return Semantics(
        checked: ticked,
        label: "Select ${contact.name}",
        child: InkWell(
          key: ValueKey("pick ${contact.id}"),
          customBorder: const CircleBorder(),
          onTap: onPick,
          onHover: (over) => overPhoto.value = over,
          child: stack,
        ),
      );
    }

    Widget content({required bool hero}) => Padding(
      padding: compact
          ? const EdgeInsets.fromLTRB(12, 8, 16, 8)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          if (compact && hashTile)
            pickable(
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: unread > 0
                      ? cs.secondaryContainer
                      : cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Symbols.tag_rounded,
                  size: 20,
                  color: unread > 0 ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
              36,
              live: hero,
            )
          else if (compact)
            pickable(
              Avatar(contact, size: 36, active: roomId, unread: unread),
              36,
              live: hero,
            )
          else
            pickable(
              HeroMode(
                enabled: hero,
                child: Hero(
                  tag: contact.id,
                  child: invite
                      ? const InviteMark(size: 40)
                      : Avatar(
                          contact,
                          size: 40,
                          active: roomId,
                          unread: unread,
                        ),
                ),
              ),
              40,
              live: hero,
            ),
          SizedBox(width: compact ? 12 : 16),
          Expanded(
            child: _RowText(
              roomId: roomId,
              contact: contact,
              time: time,
              preview: preview,
              media: media,
              unread: unread,
              delivery: delivery,
              query: query,
              failed: failed,
              invite: invite,
              covered: hero && hovered.value && actions.isNotEmpty,
            ),
          ),
        ],
      ),
    );
    return MouseRegion(
      onEnter: (e) => hovered.value = e.kind == PointerDeviceKind.mouse,
      onExit: (_) => hovered.value = false,
      // M3 two-line list item: 72 dp, 40 dp avatar, 12 dp insets inside the
      // gutter; unread is a bold name, a primary time and a primary count
      // badge.
      child: Semantics(
        selected: selected,
        // The row has no fill of its own: [_RowFill] sits still under
        // the swipe, so a swiped row never shows a second rounded edge.
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            builder: (row) => Stack(
              children: [
                TouchHold(
                  onHold: onMenu == null
                      ? null
                      : () => onMenu!(row, content(hero: false), null),
                  child: InkWell(
                    focusNode: focus,
                    borderRadius: BorderRadius.circular(16),
                    onTap: onTap,
                    onSecondaryTapDown: onMenu == null
                        ? null
                        : (_) => skipBrowserMenu(),
                    onSecondaryTapUp: onMenu == null
                        ? null
                        : (d) => onMenu!(
                            row,
                            content(hero: false),
                            d.globalPosition,
                          ),
                    // Large text makes the row taller.
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: compact ? 56 : 72),
                      child: content(hero: true),
                    ),
                  ),
                ),
                // A mouse gets the swipe actions as buttons over the row's
                // time and badge, since it cannot swipe. They fade in
                // over the time and badge, which fade out under them on
                // the same frames (#390).
                if (onMenu != null && actions.isNotEmpty)
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 12,
                    child: Center(
                      child: AnimatedSwitcher(
                        duration: c.motion,
                        child: !hovered.value
                            ? const SizedBox.shrink()
                            : Material(
                                key: const ValueKey("hover actions"),
                                color: cs.surfaceContainerHighest,
                                shape: const StadiumBorder(),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 2,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (final a in actions)
                                        IconButton(
                                          tooltip: a.on(archived: archived).$1,
                                          onPressed: () => onAction(a),
                                          iconSize: 20,
                                          visualDensity: VisualDensity.compact,
                                          color: cs.onSurfaceVariant,
                                          icon: Icon(
                                            a.on(archived: archived).$2,
                                          ),
                                        ),
                                    ],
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
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Contact>("contact", contact))
      ..add(StringProperty("roomId", roomId))
      ..add(DiagnosticsProperty<DateTime>("time", time))
      ..add(EnumProperty<Delivery>("delivery", delivery))
      ..add(IntProperty("unread", unread))
      ..add(DiagnosticsProperty<AsyncValue<String>>("preview", preview))
      ..add(DiagnosticsProperty<MediaInfo?>("media", media))
      ..add(StringProperty("query", query))
      ..add(FlagProperty("failed", value: failed, ifTrue: "failed"))
      ..add(FlagProperty("selected", value: selected, ifTrue: "selected"))
      ..add(FlagProperty("compact", value: compact, ifTrue: "compact"))
      ..add(FlagProperty("hashTile", value: hashTile, ifTrue: "hashTile"))
      ..add(FlagProperty("ticked", value: ticked, ifTrue: "ticked"))
      ..add(FlagProperty("invite", value: invite, ifTrue: "invite"))
      ..add(FlagProperty("archived", value: archived, ifTrue: "archived"))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onPick", onPick))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(
        ObjectFlagProperty<void Function(BuildContext, Widget, Offset?)>.has(
          "onMenu",
          onMenu,
        ),
      )
      ..add(IterableProperty<SwipeChoice>("actions", actions))
      ..add(
        ObjectFlagProperty<ValueChanged<SwipeChoice>>.has("onAction", onAction),
      );
  }
}

/// A chat row's fill: the open chat's highlight in the two-pane layout and
/// the wash of a ticked row (#423). It is drawn under the swipe, not on the
/// row that slides, so the row and its revealed action stay one rounded
/// shape (#425).
class _RowFill extends StatelessWidget {
  const new({required this.selected, required this.ticked});
  final bool selected;
  final bool ticked;

  @override
  Widget build(BuildContext c) => ColoredBox(
    key: const ValueKey("row fill"),
    color: selected ? Theme.of(c).hoverColor : Colors.transparent,
    child: AnimatedOpacity(
      opacity: ticked ? 0.5 : 0,
      duration: c.motion,
      curve: Curves.easeOutCubic,
      child: ColoredBox(
        color: Theme.of(c).colorScheme.secondaryContainer,
        child: const SizedBox.expand(),
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(FlagProperty("selected", value: selected, ifTrue: "selected"))
      ..add(FlagProperty("ticked", value: ticked, ifTrue: "ticked"));
  }
}

/// A chat row's name, time and preview. It watches its own room's name, so
/// a rename rebuilds this row, not the inbox.
class _RowText extends ConsumerWidget {
  const new({
    required this.roomId,
    required this.contact,
    required this.time,
    required this.preview,
    required this.unread,
    this.media,
    this.delivery = Delivery.received,
    this.query = "",
    this.failed = false,
    this.invite = false,
    this.covered = false,
  });
  final String roomId;

  /// The name shown until the room has its own.
  final Contact contact;
  final DateTime time;

  /// Loading while the core still looks for the room's newest message;
  /// then its text, empty in a chat with no messages yet (#330).
  final AsyncValue<String> preview;
  final MediaInfo? media;
  final int unread;

  /// The latest message's state: yours lead with "You:" and a tick, two
  /// once someone has read it (only networks with receipts send one).
  final Delivery delivery;

  /// Search text: matches in the name and preview are bold, so it is
  /// obvious why a row is listed.
  final String query;

  /// A pin, mute or other menu change didn't save: the preview line says so.
  final bool failed;

  /// An unanswered invite: a full Matrix ID, then what it says it is to, as
  /// plain text.
  final bool invite;

  /// The hover actions sit over the time and count, which hide meanwhile.
  final bool covered;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final String name =
        ref.watch(roomNameProvider(session, roomId)) ?? contact.name;
    final ColorScheme cs = Theme.of(c).colorScheme;
    final bool bold = unread > 0;
    final bool own =
        delivery != Delivery.received && delivery != Delivery.system;
    final String text = preview.value ?? "";
    // A sign-in code leads its preview as digits to tap (#443); a search
    // shows the words it matched instead.
    final bool direct = ref.watch(
      roomMapProvider(session)
          .select((m) => m.value?[roomId]?.isDirect ?? false),
    );
    final VerificationCode? code =
        invite || own || media != null || query.isNotEmpty || failed
        ? null
        : verificationCode(
            text,
            CodeSource.of(direct: direct, name: contact.name),
          );
    final ({IconData? icon, String text}) parsed = invite
        ? (icon: null, text: text)
        : media != null
        ? mediaPreview(media!)
        : previewPresentation(text);
    final String shown = own ? "You: ${parsed.text}" : parsed.text;
    final bool showThumb = media != null && QuoteThumb.shows(media!);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text.rich(
                searchHits(
                  name,
                  query,
                  type(
                    16,
                    bold ? FontWeight.w700 : FontWeight.w500,
                    cs.onSurface,
                  ).copyWith(letterSpacing: .15),
                  cs.primary,
                ),
                // The server part, at the end, is what tells one sender from
                // another, so an ID takes the lines it needs.
                maxLines: invite ? null : 1,
                overflow: invite ? null : TextOverflow.ellipsis,
              ),
            ),
            GhostMark(contact: contact),
            const SizedBox(width: 8),
            AnimatedOpacity(
              opacity: covered ? 0 : 1,
              duration: c.motion,
              child: Ago(
                time,
                style: type(
                  12,
                  bold ? FontWeight.w600 : FontWeight.w400,
                  bold ? cs.primary : cs.onSurfaceVariant,
                ).merge(figures),
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        if (failed)
          Row(
            spacing: 4,
            children: [
              Icon(Symbols.error_rounded, size: 16, color: cs.error, fill: 1),
              Expanded(
                child: Text(
                  "Not saved. Check the connection.",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: type(
                    14,
                    FontWeight.w400,
                    cs.error,
                  ).copyWith(letterSpacing: .25),
                ),
              ),
            ],
          )
        else
          Row(
            children: [
              if (own &&
                  delivery != Delivery.failed &&
                  text.trim().isNotEmpty) ...[
                Icon(
                  delivery == Delivery.read
                      ? Symbols.done_all_rounded
                      : Symbols.check_rounded,
                  size: 16,
                  semanticLabel: delivery == Delivery.read ? "Read" : "Sent",
                  color: delivery == Delivery.read
                      ? cs.primary
                      : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
              ],
              if (!preview.isLoading && showThumb) ...[
                QuoteThumb(
                  media: media!,
                  size: 18,
                  fallback: Icon(
                    QuoteThumb.icon(media!),
                    size: 15,
                    color: bold ? cs.onSurface : cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 4),
              ] else if (!preview.isLoading && parsed.icon != null) ...[
                Icon(
                  parsed.icon,
                  size: 15,
                  color: bold ? cs.onSurface : cs.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
              ],
              if (code != null) ...[
                CodeChip(roomId: roomId, code: code),
                const SizedBox(width: 6),
              ],
              Expanded(
                // A row still filling its preview gets a skeleton line; a
                // chat with no messages leaves the line empty (Eli, #330).
                child: preview.isLoading
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: 160,
                          height: 10,
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ),
                      )
                    : Text.rich(
                        query.isEmpty && !invite
                            ? bodySpan(
                                flatText(shown),
                                type(
                                  14,
                                  FontWeight.w400,
                                  bold ? cs.onSurface : cs.onSurfaceVariant,
                                ).copyWith(letterSpacing: .25),
                                link: bold ? cs.onSurface : cs.onSurfaceVariant,
                              )
                            : searchHits(
                                searchSnippet(
                                  flatText(previewOf(shown)),
                                  query,
                                ),
                                query,
                                type(
                                  14,
                                  FontWeight.w400,
                                  bold ? cs.onSurface : cs.onSurfaceVariant,
                                ).copyWith(letterSpacing: .25),
                                cs.primary,
                              ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
              ),
              if (bold) ...[
                const SizedBox(width: 8),
                AnimatedOpacity(
                  opacity: covered ? 0 : 1,
                  duration: c.motion,
                  child: _Count(unread),
                ),
              ] else
                AnimatedOpacity(
                  opacity: covered ? 0 : 1,
                  duration: c.motion,
                  child: ReadWaitingMark(contact: contact),
                ),
            ],
          ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("roomId", roomId))
      ..add(DiagnosticsProperty<Contact>("contact", contact))
      ..add(DiagnosticsProperty<DateTime>("time", time))
      ..add(DiagnosticsProperty<AsyncValue<String>>("preview", preview))
      ..add(DiagnosticsProperty<MediaInfo?>("media", media))
      ..add(IntProperty("unread", unread))
      ..add(EnumProperty<Delivery>("delivery", delivery))
      ..add(StringProperty("query", query))
      ..add(FlagProperty("failed", value: failed, ifTrue: "failed"))
      ..add(FlagProperty("invite", value: invite, ifTrue: "invite"))
      ..add(FlagProperty("covered", value: covered, ifTrue: "covered"));
  }
}

/// In the unread count's place on a chat read here whose receipt still waits
/// for a connection (#462).
class ReadWaitingMark extends ConsumerWidget {
  const new({required this.contact, this.onPhoto = false, super.key});
  final Contact contact;

  /// Over a pin's photo, it needs a fill of its own.
  final bool onPhoto;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final bool waiting = ref.watch(
      roomReadsProvider(session).select(
        (reads) =>
            contact.routes.any((r) => reads[r.roomId] == PendingRead.waiting),
      ),
    );
    if (!waiting) return const SizedBox.shrink();
    const label = "Read here. Waiting for a connection to sync";
    final ColorScheme cs = Theme.of(c).colorScheme;
    final icon = Icon(
      Symbols.cloud_off_rounded,
      size: onPhoto ? 14 : 16,
      color: cs.onSurfaceVariant,
    );
    return Tooltip(
      message: label,
      child: onPhoto
          ? Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                color: cs.surfaceContainerHighest,
                shape: BoxShape.circle,
              ),
              child: icon,
            )
          : Padding(
              padding: const EdgeInsetsDirectional.only(start: 8),
              child: icon,
            ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Contact>("contact", contact))
      ..add(FlagProperty("onPhoto", value: onPhoto, ifTrue: "on photo"));
  }
}

/// What the selection bar would do to the ticked chats: true where at least
/// one of them is still unread, unmuted, unpinned or out of the archive.
typedef _Batch = ({bool? read, bool mute, bool pin, bool archive});

/// The bottom bar's two faces (#423). While chats are ticked the selection
/// bar stands where the toolbar was, in the same 52 dp, and the two trade
/// places in one fade, so neither pops in. The selection bar is built only
/// while some of it shows.
class _SelectionSwap extends HookWidget {
  const new({
    required this.count,
    required this.batch,
    required this.onClear,
    required this.onAction,
    required this.child,
  });
  final int count;
  final _Batch batch;
  final VoidCallback onClear;
  final void Function(ChatAction, {required bool on}) onAction;

  /// The toolbar shown while nothing is ticked.
  final Widget child;

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    // The bar keeps its last count and actions while it fades away.
    final ObjectRef<({_Batch batch, int count})> last = useRef((
      count: count,
      batch: batch,
    ));
    if (count > 0) last.value = (count: count, batch: batch);
    final (count: int n, batch: _Batch b) = last.value;
    final bool on = count > 0;
    final AnimationController fade = useAnimationController(
      initialValue: on ? 1 : 0,
    );
    final Duration motion = c.motion;
    useEffect(() {
      fade.animateTo(on ? 1 : 0, duration: motion);
      return null;
    }, [on, motion]);
    final double shown = Curves.easeOutCubic.transform(useAnimation(fade));
    Widget action(
      String tip,
      IconData icon,
      ChatAction a, {
      required bool to,
    }) => IconButton(
      tooltip: tip,
      onPressed: () => onAction(a, on: to),
      iconSize: 22,
      visualDensity: VisualDensity.compact,
      color: cs.onSurfaceVariant,
      icon: Icon(icon),
    );
    Widget face(double opacity, Widget bar, {required bool live}) =>
        IgnorePointer(
          ignoring: !live,
          child: ExcludeSemantics(
            excluding: !live,
            child: ExcludeFocus(
              excluding: !live,
              child: Opacity(opacity: opacity, child: bar),
            ),
          ),
        );
    return Stack(
      children: [
        face(1 - shown, child, live: !on),
        if (shown > 0)
          Positioned.fill(
            child: face(
              shown,
              live: on,
              DecoratedBox(
                key: const ValueKey("selection bar"),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x99000000),
                      blurRadius: 8,
                      offset: Offset(0, 2),
                    ),
                  ],
                ),
                child: Material(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(26),
                  clipBehavior: Clip.antiAlias,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: "Clear selection",
                          onPressed: onClear,
                          iconSize: 22,
                          visualDensity: VisualDensity.compact,
                          color: cs.onSurfaceVariant,
                          icon: const Icon(Symbols.close_rounded),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              "$n selected",
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type(
                                14,
                                FontWeight.w600,
                                cs.onSurface,
                              ).merge(figures),
                            ),
                          ),
                        ),
                        if (b.read case final read?)
                          action(
                            read ? "Mark as read" : "Mark as unread",
                            read
                                ? Symbols.mark_chat_read_rounded
                                : Symbols.mark_chat_unread_rounded,
                            ChatAction.read,
                            to: read,
                          ),
                        action(
                          b.mute ? "Mute" : "Unmute",
                          b.mute
                              ? Symbols.notifications_off_rounded
                              : Symbols.notifications_rounded,
                          ChatAction.mute,
                          to: b.mute,
                        ),
                        action(
                          b.pin ? "Pin" : "Unpin",
                          b.pin
                              ? Symbols.keep_rounded
                              : Symbols.keep_off_rounded,
                          ChatAction.pin,
                          to: b.pin,
                        ),
                        action(
                          b.archive ? "Archive" : "Unarchive",
                          b.archive
                              ? Symbols.archive_rounded
                              : Symbols.unarchive_rounded,
                          ChatAction.archive,
                          to: b.archive,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IntProperty("count", count))
      ..add(DiagnosticsProperty<_Batch>("batch", batch))
      ..add(ObjectFlagProperty<VoidCallback>.has("onClear", onClear))
      ..add(
        ObjectFlagProperty<void Function(ChatAction, {required bool on})>.has(
          "onAction",
          onAction,
        ),
      );
  }
}

/// The inbox's M3 floating toolbar (locked 12-02 18:41, mock o.png): Search,
/// a divider, then the windows, and a separate 52 dp New chat FAB. The
/// selected slot is as wide as its label and the others are 38 dp. Agents is
/// off by default.
///
/// One marker shows the selection. It sits where [motion] has it, so it
/// follows a finger dragged along the bar and every slot's width, icon and
/// label move with it on the same frame (#386).
class _Toolbar extends StatelessWidget {
  const new({
    required this.motion,
    required this.onSelect,
    required this.onGrab,
    required this.onNewChat,
  });
  final _TabMotion motion;
  final ValueChanged<String> onSelect;

  /// A finger takes hold of the marker.
  final VoidCallback onGrab;
  final VoidCallback onNewChat;

  static const List<String> tabs = ["Search", "Chats", "Channels"];
  static const List<IconData> _icons = [
    Symbols.search_rounded,
    Symbols.chat_bubble_rounded,
    Symbols.tag_rounded,
  ];

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    const shadow = [
      BoxShadow(color: Color(0x99000000), blurRadius: 8, offset: Offset(0, 2)),
    ];
    final TextStyle label = DefaultTextStyle.of(c).style
        .merge(type(14, FontWeight.w600, cs.onSecondaryContainer));
    // A selected slot fits its label: 14 dp, the icon, 7 dp, the label and
    // 14 dp.
    final List<double> chips = [
      for (final name in tabs)
        () {
          final painter = TextPainter(
            text: TextSpan(text: name, style: label),
            textDirection: Directionality.of(c),
            textScaler: MediaQuery.textScalerOf(c),
            maxLines: 1,
          )..layout();
          final double width = (56 + painter.width).ceilToDouble();
          painter.dispose();
          return width;
        }(),
    ];
    return LayoutBuilder(
      builder: (c, limits) {
        // Everything but the selected slot takes 159 dp: the pill's 7 dp
        // edges, two bare slots, the divider, the windows' gaps and the New
        // chat button. Labels show only where the widest one fits, so the
        // bar never changes kind between tabs.
        final bool labelled = limits.maxWidth >= 159 + chips.reduce(math.max);
        return SizedBox(
          height: 52,
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(26),
                  boxShadow: shadow,
                ),
                child: Material(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(26),
                  clipBehavior: Clip.antiAlias,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    // A finger's swipe; a mouse clicks the tab.
                    supportedDevices: const {
                      PointerDeviceKind.touch,
                      PointerDeviceKind.stylus,
                      PointerDeviceKind.invertedStylus,
                    },
                    onHorizontalDragStart: (_) => onGrab(),
                    onHorizontalDragUpdate: (d) =>
                        motion.drag(d.primaryDelta! / _TabMotion.reach),
                    onHorizontalDragEnd: (d) =>
                        motion.release(d.primaryVelocity!),
                    child: Padding(
                      // 7 dp all round: a 52 dp pill like the FAB, per
                      // desktop9.
                      padding: const EdgeInsets.all(7),
                      child: AnimatedBuilder(
                        animation: motion.position,
                        builder: (c, _) {
                          // Only the marker goes past an end.
                          final double seen = motion.at;
                          final double at = seen.clamp(
                            0,
                            (tabs.length - 1).toDouble(),
                          );
                          // How selected each slot is, from 0 to 1.
                          final List<double> on = [
                            for (var i = 0; i < tabs.length; i++)
                              (1 - (at - i).abs()).clamp(0.0, 1.0),
                          ];
                          final List<double> widths = [
                            for (var i = 0; i < tabs.length; i++)
                              if (labelled)
                                38 + (chips[i] - 38) * on[i]
                              else
                                38.0,
                          ];
                          // Search, the 11 dp divider, then the windows 3 dp
                          // apart.
                          final List<double> lefts = [
                            0.0,
                            widths[0] + 11,
                            widths[0] + 11 + widths[1] + 3,
                          ];
                          // The marker runs straight from one slot's
                          // resting place to the next, so it never doubles
                          // back while the slots change width under it.
                          (double, double) rest(int i) {
                            final List<double> w = [
                              for (var j = 0; j < tabs.length; j++)
                                if (labelled && j == i) chips[j] else 38.0,
                            ];
                            final double left = switch (i) {
                              0 => 0.0,
                              1 => w[0] + 11,
                              _ => w[0] + 11 + w[1] + 3,
                            };
                            return (left, left + w[i]);
                          }

                          final int from = at.floor().clamp(0, tabs.length - 2);
                          final double part = seen - from;
                          final (double fromStart, double fromEnd) = rest(from);
                          final (double toStart, double toEnd) = rest(from + 1);
                          final double start =
                              fromStart + (toStart - fromStart) * part;
                          final double end = fromEnd + (toEnd - fromEnd) * part;
                          return SizedBox(
                            width: lefts[2] + widths[2] + 3,
                            height: 38,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Positioned(
                                  left: start,
                                  width: end - start,
                                  top: 0,
                                  bottom: 0,
                                  child: DecoratedBox(
                                    key: const ValueKey("tab marker"),
                                    decoration: BoxDecoration(
                                      color: cs.secondaryContainer,
                                      borderRadius: BorderRadius.circular(19),
                                    ),
                                  ),
                                ),
                                // The divider gives way while the marker
                                // crosses it.
                                Positioned(
                                  left: widths[0] + 5,
                                  top: 7,
                                  child: Opacity(
                                    opacity: at >= 1
                                        ? 1
                                        : ((at - 0.5).abs() * 2).clamp(0, 1),
                                    child: SizedBox(
                                      width: 1,
                                      height: 24,
                                      child: ColoredBox(
                                        color: cs.outlineVariant,
                                      ),
                                    ),
                                  ),
                                ),
                                for (var i = 0; i < tabs.length; i++)
                                  Positioned(
                                    left: lefts[i],
                                    width: widths[i],
                                    top: 0,
                                    bottom: 0,
                                    child: _slot(
                                      cs,
                                      label,
                                      i,
                                      on[i],
                                      selected: at.round() == i,
                                      labelled: labelled,
                                    ),
                                  ),
                              ],
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
              const Spacer(),
              DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(17),
                  boxShadow: shadow,
                ),
                child: SizedBox.square(
                  dimension: 52,
                  child: FloatingActionButton(
                    tooltip: "New chat",
                    heroTag: null,
                    elevation: 0,
                    backgroundColor: cs.primaryContainer,
                    foregroundColor: cs.onPrimaryContainer,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(17),
                    ),
                    onPressed: onNewChat,
                    child: const Icon(Symbols.add_rounded, size: 26),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// One destination: its icon, and its label as far as it is selected.
  Widget _slot(
    ColorScheme cs,
    TextStyle label,
    int i,
    double on, {
    required bool selected,
    required bool labelled,
  }) {
    // The icon is centred in a bare slot and 14 dp in under a label.
    final double inset = labelled ? 8.5 + 5.5 * on : 8.5;
    return Semantics(
      button: true,
      selected: selected,
      label: tabs[i],
      child: Tooltip(
        message: tabs[i],
        child: InkWell(
          borderRadius: BorderRadius.circular(19),
          onTap: () => onSelect(tabs[i]),
          child: ClipRect(
            child: Stack(
              children: [
                Positioned(
                  left: inset,
                  top: 0,
                  bottom: 0,
                  child: Icon(
                    _icons[i],
                    size: 21,
                    fill: on,
                    color: Color.lerp(
                      cs.onSurfaceVariant,
                      cs.onSecondaryContainer,
                      on,
                    ),
                  ),
                ),
                if (tabs[i] == "Channels")
                  Positioned(
                    left: inset + 15,
                    top: 6,
                    child: const _ChannelsDot(),
                  ),
                // The label comes in over the second half, once the slot
                // has room for most of it.
                if (labelled && on > 0.5)
                  Positioned(
                    left: inset + 28,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: Opacity(
                        opacity: (on - 0.5) * 2,
                        child: ExcludeSemantics(
                          child: Text(
                            tabs[i],
                            maxLines: 1,
                            softWrap: false,
                            style: label,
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
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<_TabMotion>("motion", motion))
      ..add(ObjectFlagProperty<ValueChanged<String>>.has("onSelect", onSelect))
      ..add(ObjectFlagProperty<VoidCallback>.has("onGrab", onGrab))
      ..add(ObjectFlagProperty<VoidCallback>.has("onNewChat", onNewChat));
  }
}

/// The dot on the Channels tab while a channel that isn't muted is unread
/// (#42): chats go there by themselves, and Chats' Unread leaves them out.
/// It takes no room of its own, so a tab is the same size with and without.
class _ChannelsDot extends ConsumerWidget {
  const new({this.label = "Unread"});

  /// What a screen reader says: more where no tab names the channels.
  final String label;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final bool unread = ref.watch(
      channelsUnreadProvider(ref.watch(currentSessionProvider)),
    );
    return AnimatedOpacity(
      opacity: unread ? 1 : 0,
      duration: c.motion,
      child: UnreadDot(label: label),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("label", label));
  }
}
