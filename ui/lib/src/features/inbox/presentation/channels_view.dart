part of "inbox_page.dart";

/// Where channels without a server sit: a Telegram broadcast channel, or a
/// chat moved to Channels by hand. A Matrix space's room sits under its space
/// instead, and a moved group from a bridged community under that community.
const _communities = "Communities";

/// A server, workspace, space or community with its channels, newest first.
/// `server` is false for [_communities], whose channels each keep their own
/// avatar.
///
/// `waiting` are its chats that are still in Chats: a bridged community's
/// groups, which are never moved for you, and a Matrix space's rooms that
/// were moved back. They are listed here to browse, and to send over by hand
/// (#248, #42).
///
/// `id` tells groups apart: the network with the name, since a Matrix space
/// and a Discord server may share a name. It is the bare name while only one
/// group has it, which is also what the fold preference was first stored
/// under.
typedef _Group = ({
  String id,
  String name,
  bool server,
  List<ThreadRow> rows,
  List<ThreadRow> waiting,
  Endpoint route,
  int unread,
  bool quiet,
});

/// "3 channels · Discord". Communities spans networks, so it names none. A
/// space with nothing sent to Channels yet counts its chats instead.
String _detail(_Group g, String label) {
  final String count = switch ((g.rows.length, g.waiting.length)) {
    (0, 1) => "1 chat",
    (0, final int n) => "$n chats",
    (1, _) => "1 channel",
    (final int n, _) => "$n channels",
  };
  return g.server ? "$count · $label" : count;
}

/// The Channels tab (#436): a strip of servers to filter by, then either
/// everything (pinned chips, unread channels, a folding card per server) or
/// one server's channels with its muted ones last.
///
/// The rows are the inbox's own ([_tile]), so swipes, the hold menu
/// and the selected highlight are the same code as in Chats.
@Dependencies([inboxView, InboxFilters, InboxPicks, InboxActions])
class _ChannelsView extends HookConsumerWidget {
  const new();

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final LoomSession session = ref.watch(currentSessionProvider);
    final InboxView view = ref.watch(inboxViewProvider);
    // Every channel in the inbox, pinned ones included.
    final List<ThreadRow> rows = [
      for (final id in view.visible) view.entries[id]!.row,
    ];
    final List<ThreadRow> waiting = [
      for (final id in view.waiting) view.entries[id]!.row,
    ];
    final IMap<String, String?> servers = ref.watch(
      roomMapProvider(session).select(
        (rooms) => IMap({
          for (final r in [...rows, ...waiting])
            r.latest.roomId: rooms.value?[r.latest.roomId]?.server,
        }),
      ),
    );
    final String? selectedId = _openChatId(c, ref);
    // Null is All. A server that has gone falls back to it below.
    final ValueNotifier<String?> picked = useState<String?>(null);
    // What the page under the strip is of. It changes while it does not show.
    final ValueNotifier<String?> shown = useState<String?>(null);
    final FadeSwap swap = useFadeSwap();
    void pick(String? id) {
      if (id == picked.value) return;
      picked.value = id;
      swap.run(c, () => shown.value = id);
    }

    Endpoint routeOf(ThreadRow r) => r.contact.routes.firstWhere(
      (e) => e.roomId == r.latest.roomId,
      orElse: () => r.contact.routes.first,
    );
    // Null is Communities. A server is its network and its name, so a
    // Matrix space and a Discord server of one name stay two groups.
    final sorted =
        <
          (Network, String)?,
          ({List<ThreadRow> rows, List<ThreadRow> waiting})
        >{};
    for (final (list, moved) in [(rows, true), (waiting, false)]) {
      for (final r in list) {
        final String? server = servers[r.latest.roomId];
        // A chat without a server has nowhere to wait.
        if (server == null && !moved) continue;
        final ({List<ThreadRow> rows, List<ThreadRow> waiting}) g =
            sorted[server == null ? null : (routeOf(r).network, server)] ??= (
              rows: [],
              waiting: [],
            );
        (moved ? g.rows : g.waiting).add(r);
      }
    }
    final named = <String, int>{_communities: 1};
    for (final (Network, String)? key in sorted.keys) {
      if (key case (_, final name)) named[name] = (named[name] ?? 0) + 1;
    }
    int newest(ThreadRow a, ThreadRow b) =>
        b.latest.time.compareTo(a.latest.time);
    final groups = <_Group>[
      for (final MapEntry(:key, :value) in sorted.entries)
        (
          id: switch (key) {
            null => _communities,
            (_, final name) when named[name] == 1 => name,
            (final network, final name) => "${network.name}/$name",
          },
          name: key?.$2 ?? _communities,
          server: key != null,
          rows: value.rows..sort(newest),
          waiting: value.waiting..sort(newest),
          route: routeOf(value.rows.firstOrNull ?? value.waiting.first),
          unread: value.rows
              .where((r) => !r.muted)
              .fold(0, (sum, r) => sum + r.unread),
          quiet: value.rows.every((r) => r.muted),
        ),
    ];
    // Servers with something unread lead, then the most recently active,
    // then spaces with nothing in Channels yet; Communities is always last.
    int rank(_Group g) => !g.server
        ? 3
        : g.rows.isEmpty
        ? 2
        : g.unread > 0
        ? 0
        : 1;
    DateTime latest(_Group g) =>
        (g.rows.firstOrNull ?? g.waiting.first).latest.time;
    groups.sort((a, b) {
      final int by = rank(a) - rank(b);
      return by != 0 ? by : latest(b).compareTo(latest(a));
    });
    // All lists what is in Channels: a space still waiting has only a tile.
    final List<int> listed = [
      for (final (i, g) in groups.indexed)
        if (g.rows.isNotEmpty) i,
    ];
    final (:IList<String> labels, :IList<bool> folds) = ref.watch(
      controlProvider(session).select(
        (p) => (
          labels: [
            for (final g in groups)
              p.label(g.route.roomId, g.route.network.label),
          ].lock,
          // A server whose channels are all muted starts folded.
          folds: [
            for (final g in groups) p.value("channels.fold/${g.id}", g.quiet),
          ].lock,
        ),
      ),
    );
    final int at = groups.indexWhere((g) => g.id == shown.value);
    final List<ThreadRow> active = [
      for (final r in rows)
        if (r.unread > 0 && !r.muted) r,
    ]..sort((a, b) => b.latest.time.compareTo(a.latest.time));

    // With nothing unread there is no menu.
    bool unread(List<ThreadRow> of) => of.any((r) => r.unread > 0);
    // A server's menu, or that of All: beside [at], or at a right-click.
    Future<void> menu(
      BuildContext at,
      Offset? pointer,
      List<ThreadRow> of,
    ) async {
      final InboxActions actions = ref.read(inboxActionsProvider.notifier);
      final GhostController ghost = ref.read(ghostProvider(session));
      // Ghost Mode keeps a chat unread.
      if (!of.any(
        (r) =>
            r.unread > 0 &&
            r.contact.routes.any((e) => !ghost.isRoomProtected(e.roomId)),
      )) {
        return;
      }
      final box = at.findRenderObject()! as RenderBox;
      final bool? read = await showContextMenu(
        at,
        label: "Server menu",
        at: pointer == null
            ? box.localToGlobal(Offset.zero) & box.size
            : pointer & Size.zero,
        entries: const [
          MenuEntry(Symbols.mark_chat_read_rounded, "Mark all as read", true),
        ],
      );
      if (read == null) return;
      await actions.markRead([for (final r in of) view.entries[r.contact.id]!]);
    }

    Widget card(List<Widget> children) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: _gutter),
      child: Material(
        color: Theme.of(c).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(22),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
    @Dependencies([inboxView, InboxFilters, InboxPicks, InboxActions])
    List<Widget> channels(_Group g, Iterable<ThreadRow> of) => [
      for (final r in of)
        _tile((
          id: r.contact.id,
          prefix: "card ",
          tagged: false,
          compact: true,
          hash: g.server,
        )),
    ];

    return SliverMainAxisGroup(
      slivers: [
        SliverToBoxAdapter(
          child: SideScroll(
            key: const ValueKey("channel servers"),
            padding: const EdgeInsets.fromLTRB(_gutter, 8, _gutter, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _StripTile(
                  key: const ValueKey("strip"),
                  name: "All",
                  selected: !groups.any((g) => g.id == picked.value),
                  unread: groups.fold(0, (sum, g) => sum + g.unread),
                  onTap: () => pick(null),
                  onMenu: !unread(rows)
                      ? null
                      : (tile, pointer) => unawaited(menu(tile, pointer, rows)),
                ),
                for (final g in groups)
                  _StripTile(
                    key: ValueKey("strip ${g.id}"),
                    name: g.name,
                    network: g.server ? g.route.network : null,
                    selected: g.id == picked.value,
                    unread: g.unread,
                    onTap: () => pick(g.id),
                    onMenu: !unread(g.rows)
                        ? null
                        : (tile, pointer) =>
                              unawaited(menu(tile, pointer, g.rows)),
                  ),
              ],
            ),
          ),
        ),
        SliverFadeTransition(
          opacity: swap.shown,
          sliver: SliverMainAxisGroup(
            slivers: [
              if (at >= 0) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: card([
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
                        child: Row(
                          children: [
                            Expanded(
                              child: _GroupTitle(
                                name: groups[at].name,
                                network: groups[at].server
                                    ? groups[at].route.network
                                    : null,
                                detail: _detail(groups[at], labels[at]),
                              ),
                            ),
                            IconButton(
                              tooltip: "Back to all channels",
                              onPressed: () => pick(null),
                              icon: const Icon(Symbols.close_rounded, size: 22),
                            ),
                          ],
                        ),
                      ),
                    ]),
                  ),
                ),
                if (groups[at].rows.any((r) => !r.muted))
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: card([
                        const SizedBox(height: 6),
                        ...channels(
                          groups[at],
                          groups[at].rows.where((r) => !r.muted),
                        ),
                        const SizedBox(height: 6),
                      ]),
                    ),
                  ),
                // Muted channels wait at the bottom, dimmed.
                if (groups[at].rows.any((r) => r.muted)) ...[
                  const SliverToBoxAdapter(
                    child: Section("Muted", inset: _gutter + 12),
                  ),
                  SliverToBoxAdapter(
                    child: Opacity(
                      opacity: .56,
                      child: card([
                        const SizedBox(height: 6),
                        ...channels(
                          groups[at],
                          groups[at].rows.where((r) => r.muted),
                        ),
                        const SizedBox(height: 6),
                      ]),
                    ),
                  ),
                ],
                // Its chats that are still in Chats, or were moved back: to
                // open from here or to send over together.
                if (groups[at].waiting.isNotEmpty) ...[
                  const SliverToBoxAdapter(
                    child: Section("Still in Chats", inset: _gutter + 12),
                  ),
                  SliverToBoxAdapter(
                    child: card([
                      const SizedBox(height: 6),
                      for (final r in groups[at].waiting)
                        _tile((
                          id: r.contact.id,
                          prefix: "waiting ",
                          tagged: false,
                          compact: true,
                          hash: false,
                        )),
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 2, 12, 8),
                          child: TextButton.icon(
                            onPressed: () => unawaited(
                              ref
                                  .read(inboxActionsProvider.notifier)
                                  .moveToChannels([
                                    for (final r in groups[at].waiting)
                                      view.entries[r.contact.id]!,
                                  ]),
                            ),
                            icon: const Icon(Symbols.tag_rounded, size: 18),
                            label: Text(
                              groups[at].waiting.length == 1
                                  ? "Move to Channels"
                                  : "Move all to Channels",
                            ),
                          ),
                        ),
                      ),
                    ]),
                  ),
                ],
              ] else ...[
                if (view.pinIds.isNotEmpty)
                  SliverToBoxAdapter(
                    child: SideScroll(
                      key: const ValueKey("channel pins"),
                      padding: const EdgeInsets.fromLTRB(
                        _gutter,
                        12,
                        _gutter,
                        0,
                      ),
                      child: Row(
                        spacing: 8,
                        children: [
                          for (final id in view.pinIds)
                            if (view.pins[id]?.entry case final entry?)
                              _PinChip(
                                key: ValueKey("pin $id"),
                                contact: entry.person,
                                unread: entry.row.unread > 0,
                                selected: selectedId == id,
                                onTap: () => _open(c, ref, entry),
                                onMenu: (chip, pointer) => unawaited(
                                  _openMenu(
                                    chip,
                                    ref,
                                    entry,
                                    _liftedPin(ref, entry),
                                    pointer: pointer,
                                    row: false,
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ),
                  ),
                // One list, so that a channel that joins Active now, the servers it
                // pushes down and the server it lifts all move together (#390).
                MovingRows(
                  scope: view.rooms.hasValue,
                  ids: [
                    if (active.isNotEmpty) "Active now",
                    for (final r in active) "active ${r.contact.id}",
                    if (listed.isNotEmpty) "Servers & communities",
                    for (final i in listed) "server ${groups[i].id}",
                  ],
                  empty: const EmptyState(
                    Symbols.tag_rounded,
                    "No channels yet",
                    "Pick a space above to see its chats and move them here.",
                  ),
                  row: (key) {
                    if (active
                            .where((r) => "active ${r.contact.id}" == key)
                            .firstOrNull
                        case final r?) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: _gutter,
                        ),
                        child: _tile((
                          id: r.contact.id,
                          prefix: "active ",
                          tagged: true,
                          compact: false,
                          hash: false,
                        )),
                      );
                    }
                    final int i = groups.indexWhere(
                      (g) => "server ${g.id}" == key,
                    );
                    if (i < 0) return Section(key, inset: _gutter + 12);
                    final _Group g = groups[i];
                    final bool folded = folds[i];
                    final Widget body = card([
                      Builder(
                        builder: (head) => TouchHold(
                          onHold: !unread(g.rows)
                              ? null
                              : () => unawaited(menu(head, null, g.rows)),
                          child: Semantics(
                            button: true,
                            expanded: !folded,
                            child: InkWell(
                              onTap: () => unawaited(
                                ref
                                    .read(controlProvider(session))
                                    .set("channels.fold/${g.id}", !folded),
                              ),
                              onSecondaryTapDown: !unread(g.rows)
                                  ? null
                                  : (_) => skipBrowserMenu(),
                              onSecondaryTapUp: !unread(g.rows)
                                  ? null
                                  : (d) => unawaited(
                                      menu(head, d.globalPosition, g.rows),
                                    ),
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  12,
                                  10,
                                  16,
                                  10,
                                ),
                                child: Row(
                                  spacing: 8,
                                  children: [
                                    Expanded(
                                      child: _GroupTitle(
                                        name: g.name,
                                        network: g.server
                                            ? g.route.network
                                            : null,
                                        detail: _detail(g, labels[i]),
                                      ),
                                    ),
                                    if (g.unread > 0) _Count(g.unread),
                                    AnimatedRotation(
                                      turns: folded ? 0 : .5,
                                      duration: c.motion,
                                      curve: Unfold.curve,
                                      child: Icon(
                                        Symbols.expand_more_rounded,
                                        size: 22,
                                        color: c.muted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      // The channels stay while the card closes over them (#390).
                      Unfold(
                        open: !folded,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            ...channels(g, g.rows),
                            const SizedBox(height: 6),
                          ],
                        ),
                      ),
                    ]);
                    return Padding(
                      key: ValueKey(key),
                      padding: const EdgeInsets.only(bottom: 8),
                      child: g.quiet
                          ? Opacity(opacity: .56, child: body)
                          : body,
                    );
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

/// A server's square: its initials on a tonal fill, since servers carry no
/// picture, with its network's mark cut into the lower right like an
/// avatar's. Without a [network] it stands for All or Communities.
class _ServerMark extends StatelessWidget {
  const new({
    required this.name,
    required this.size,
    this.network,
    this.selected = 0,
  });
  final String name;
  final double size;
  final Network? network;

  /// How far it is selected, from 0 to 1.
  final double selected;

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    final Color ink = Color.lerp(
      cs.onSurfaceVariant,
      cs.onSecondaryContainer,
      selected,
    )!;
    // One letter where two would run under the network mark.
    final String? letters = network == null
        ? null
        : initials(name, size >= 48 ? 2 : 1);
    return SizedBox.square(
      dimension: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Color.lerp(
                cs.surfaceContainerHigh,
                cs.secondaryContainer,
                selected,
              ),
              borderRadius: BorderRadius.circular(channelRadius(size)),
              border: Border.all(
                color: cs.primary.withValues(alpha: cs.primary.a * selected),
                width: 2,
              ),
            ),
            child: letters != null
                ? Text(
                    letters,
                    // The square is a fixed size, and the name is beside it.
                    textScaler: TextScaler.noScaling,
                    style: type(
                      size * .34,
                      FontWeight.w600,
                      ink,
                    ).copyWith(height: 1),
                  )
                : Icon(
                    name == "All"
                        ? Symbols.grid_view_rounded
                        : network == null
                        ? Symbols.groups_rounded
                        : Symbols.dns_rounded,
                    size: size * .46,
                    color: ink,
                  ),
          ),
          if (network case final net?)
            Positioned(
              right: 0,
              bottom: 0,
              child: MarkWrap(size: 14, ring: 1.5, child: Mark(net, size: 14)),
            ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("name", name))
      ..add(DoubleProperty("size", size))
      ..add(EnumProperty<Network?>("network", network))
      ..add(DoubleProperty("selected", selected));
  }
}

/// One choice in the server strip: the square, its unread count and a
/// one-line name. The square's fill, its letters and the name all turn on one
/// value (#390).
class _StripTile extends StatelessWidget {
  const new({
    required this.name,
    required this.selected,
    required this.unread,
    required this.onTap,
    required this.onMenu,
    this.network,
    super.key,
  });
  final String name;
  final bool selected;
  final int unread;
  final VoidCallback onTap;

  /// Opens the menu from the tile's [BuildContext]: at a right-click's
  /// global position, or null for a hold. Null has no menu.
  final void Function(BuildContext, Offset? pointer)? onMenu;
  final Network? network;

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    final void Function(BuildContext, Offset? pointer)? onMenu = this.onMenu;
    final VoidCallback? onHold = onMenu == null ? null : () => onMenu(c, null);
    return Semantics(
      button: true,
      selected: selected,
      label: name,
      value: unread > 0 ? "$unread unread" : null,
      onTap: onTap,
      onLongPress: onHold,
      excludeSemantics: true,
      child: Tooltip(
        message: name,
        // A mouse still gets the name where a hold opens the menu.
        triggerMode: onHold == null ? null : TooltipTriggerMode.manual,
        child: TouchHold(
          onHold: onHold,
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            onSecondaryTapDown: onMenu == null
                ? null
                : (_) => skipBrowserMenu(),
            onSecondaryTapUp: onMenu == null
                ? null
                : (d) => onMenu(c, d.globalPosition),
            child: SizedBox(
              width: 84,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: selected ? 1 : 0),
                  duration: c.withTheme(c.motion),
                  curve: swift,
                  builder: (_, on, _) => Column(
                    spacing: 6,
                    children: [
                      Stack(
                        clipBehavior: Clip.none,
                        children: [
                          _ServerMark(
                            name: name,
                            // Leaves 12 dp on each side, as in a chat row.
                            size: 60,
                            network: network,
                            selected: on,
                          ),
                          if (unread > 0)
                            Positioned(
                              top: -4,
                              right: -6,
                              child: _Count(unread),
                            ),
                        ],
                      ),
                      Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type(
                          12,
                          FontWeight.lerp(
                            FontWeight.w500,
                            FontWeight.w600,
                            on,
                          )!,
                          Color.lerp(cs.onSurfaceVariant, cs.onSurface, on),
                        ),
                      ),
                    ],
                  ),
                ),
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
      ..add(StringProperty("name", name))
      ..add(FlagProperty("selected", value: selected, ifTrue: "selected"))
      ..add(IntProperty("unread", unread))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(
        ObjectFlagProperty<void Function(BuildContext, Offset?)?>.has(
          "onMenu",
          onMenu,
        ),
      )
      ..add(EnumProperty<Network?>("network", network));
  }
}

/// A card's heading: the server's square, its name, and how many channels
/// it has on which network.
class _GroupTitle extends StatelessWidget {
  const new({required this.name, required this.detail, this.network});
  final String name;
  final String detail;
  final Network? network;

  @override
  Widget build(BuildContext c) => Row(
    spacing: 12,
    children: [
      _ServerMark(name: name, size: 40, network: network),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(
                16,
                FontWeight.w600,
                Theme.of(c).colorScheme.onSurface,
              ),
            ),
            Text(
              detail,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(13, FontWeight.w400, c.muted),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("name", name))
      ..add(StringProperty("detail", detail))
      ..add(EnumProperty<Network?>("network", network));
  }
}

/// A pinned channel on the Channels tab: one chip in a single scrolling
/// line, where Chats has its grid.
class _PinChip extends StatelessWidget {
  const new({
    required this.contact,
    required this.unread,
    required this.selected,
    required this.onTap,
    required this.onMenu,
    super.key,
  });
  final Contact contact;
  final bool unread;
  final bool selected;
  final VoidCallback onTap;

  /// Opens the menu from the chip's [BuildContext]: at a right-click's
  /// global position, or null for a hold.
  final void Function(BuildContext, Offset? pointer) onMenu;

  @override
  Widget build(BuildContext c) {
    final ColorScheme cs = Theme.of(c).colorScheme;
    return Semantics(
      selected: selected,
      child: Material(
        color: selected ? cs.secondaryContainer : cs.surfaceContainerHigh,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: Builder(
          builder: (chip) => TouchHold(
            onHold: () => onMenu(chip, null),
            child: InkWell(
              onTap: onTap,
              onSecondaryTapDown: (_) => skipBrowserMenu(),
              onSecondaryTapUp: (d) => onMenu(chip, d.globalPosition),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 14, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: 8,
                  children: [
                    Avatar(contact, size: 24, badges: false),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(
                        contact.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type(
                          14,
                          unread ? FontWeight.w700 : FontWeight.w500,
                          cs.onSurface,
                        ),
                      ),
                    ),
                    if (unread) const UnreadDot(),
                  ],
                ),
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
      ..add(DiagnosticsProperty<Contact>("contact", contact))
      ..add(FlagProperty("unread", value: unread, ifTrue: "unread"))
      ..add(FlagProperty("selected", value: selected, ifTrue: "selected"))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(
        ObjectFlagProperty<void Function(BuildContext, Offset?)>.has(
          "onMenu",
          onMenu,
        ),
      );
  }
}
