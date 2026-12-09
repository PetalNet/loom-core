// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";
import "dart:math" as math;

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:go_router/go_router.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "account.dart";
import "ago.dart";
import "body_text.dart";
import "build_info.dart";
import "chat_menu.dart";
import "conversation.dart";
import "live.dart";
import "mock.dart";
import "photo.dart";
import "providers.dart";
import "shell.dart";
import "style.dart";
import "web_notify.dart";

/// A pin's short label: a person's first name, but a whole group name
/// ("diddyblud, 26096" must not become "diddyblud,").
/// A pin tile's label, as Beeper's pins row has it: a DM shows its
/// person's first name ("Jeff" for "Jeff Hasenkamp", even when the room's
/// computed name lists a bridge user after a comma); a group or a named
/// room ("Notes to self") shows its whole name. The chat list and header
/// keep the full name.
String pinLabel(String name, {required bool direct}) {
  final n = name.trim();
  if (!direct) return n;
  final first = n.split(",").first.trim().split(RegExp(r"\s+")).first;
  return first.length < 2 ? n : first;
}

class Inbox extends HookConsumerWidget {
  const new({required this.session, super.key, this.search = false});
  final LoomSession session;
  final bool search;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final filter = useState(search ? "All" : "Chats");
    final query = useState("");
    // The chat whose last menu action failed: its row says so in place of
    // its preview until the next action (no snackbars, Eli).
    final failed = useState<String?>(null);
    final scroll = useScrollController();
    // Local to the fixture session; no receipt is sent.
    final read = useState<ISet<String>>(const ISetConst({}));
    void open(Contact p, {String? room}) {
      if (session is MockLoom) read.value = read.value.add(p.id);
      ref.read(preferencesProvider.notifier).tick();
      if (GoRouter.maybeOf(c) case final router?) {
        router.go(
          Uri(pathSegments: ["", "room", room ?? p.routes.first.roomId])
              .toString(),
        );
        return;
      }
      // Phones select too, so widening the window keeps this chat open.
      ref.read(selectedChatProvider.notifier).open((
        personId: p.id,
        roomId: room,
      ));
      if (isWide(c)) return;
      unawaited(
        go<void>(
          c,
          Conversation(
            session: session,
            person: p,
            initialRoom: room,
            tick: ref.read(preferencesProvider.notifier).tick,
          ),
        ),
      );
    }

    void directory(String title) {
      unawaited(
        go<void>(
          c,
          DirectoryPage(
            title: title,
            session: session,
            settings: SettingsPage(session: session),
            onOpen: open,
          ),
        ),
      );
    }

    final s = ref.watch(
      inboxRowsProvider(session, all: !search && filter.value == "Chats"),
    );
    final serverNetworks = {
      for (final n in [Network.discord, Network.slack])
        if (ref
            .watch(networkOptionsProvider(n))
            .contains(NetworkOption.servers))
          n,
    };
    final rooms = {
      for (final r
          in ref.watch(roomListProvider(session)).value ?? <RoomSummary>[])
        r.id: r,
    };
    final data = s.value?.unlock ?? <ThreadRow>[];
    final visible = data
        .where(
          (r) =>
              (search && filter.value == "All" ||
                  r.folder ==
                      (filter.value == "Archive"
                          ? Folder.archive
                          : filter.value == "Low"
                          ? Folder.low
                          : filter.value == "Bridges"
                          ? Folder.bridges
                          : Folder.inbox)) &&
              (search || r.contact.kind.name == filter.value.toLowerCase()) &&
              (r.contact.name.toLowerCase().contains(
                    query.value.toLowerCase(),
                  ) ||
                  _flat(previewOf(r.latest.body))
                      .toLowerCase()
                      .contains(query.value.toLowerCase())),
        )
        .toList();
    // Search ranks name matches above message matches (review 12-03); the
    // sort is stable, so each group keeps its recency order.
    if (query.value.isNotEmpty) {
      final q = query.value.toLowerCase();
      final order = {for (final (i, r) in visible.indexed) r: i};
      int rank(ThreadRow r) =>
          (r.contact.name.toLowerCase().contains(q) ? 0 : 1 << 20) + order[r]!;
      visible.sort((a, b) => rank(a) - rank(b));
    }
    // The top grid (desktop9): the user's pinned (m.favourite) chats.
    // In Beeper's order (the m.favourite tag's `order`), not by recency.
    final pinned = byPinOrder(
      visible.where((r) => r.pinned).toList(),
      rooms,
    ).take(6).toList();
    // Only m.favourite rooms pin; with none the grid is hidden.
    final pins = search || filter.value != "Chats" ? <ThreadRow>[] : pinned;
    visible.removeWhere(pins.contains);
    // Channels sit under their server or workspace, else their network
    // (#103, #42): the most recently active group first, each in recency
    // order. Maps the row index that starts a group to its heading.
    final headers = <int, String>{};
    if (!search && filter.value == "Channels") {
      final groups = <String, List<ThreadRow>>{};
      for (final r in visible) {
        final route = r.contact.routes.firstWhere(
          (e) => e.roomId == r.latest.roomId,
          orElse: () => r.contact.routes.first,
        );
        (groups[rooms[r.latest.roomId]?.server ?? route.network.label] ??= [])
            .add(r);
      }
      visible
        ..clear()
        ..addAll(groups.values.expand((g) => g));
      var at = 0;
      for (final MapEntry(:key, :value) in groups.entries) {
        headers[at] = key;
        at += value.length;
      }
    }
    void pick(ThreadRow r) {
      open(r.contact, room: r.latest.roomId);
    }

    // People can be combined by hand; group chats cannot.
    final listed = ref.watch(roomListProvider(session)).value;
    final direct = {
      for (final room in listed ?? const IListConst(<RoomSummary>[]))
        if (room.isDirect) room.id,
    };
    // Chat-row long-press (stock1, 4); right-click on desktop and web.
    Future<void> rowMenu(
      BuildContext at,
      ThreadRow r,
      Widget lifted, {
      bool row = true,
    }) async {
      final box = at.findRenderObject()! as RenderBox;
      final origin = box.localToGlobal(Offset.zero);
      final picked = await showChatMenu(
        c,
        row: r,
        lifted: lifted,
        // A grid tile lifts as a full-width row at the tile's top.
        from: row
            ? origin & box.size
            : Rect.fromLTWH(
                0,
                origin.dy,
                math.min(384, MediaQuery.sizeOf(c).width),
                72,
              ),
        canArchive: true,
        canCombine: r.contact.routes.every((e) => direct.contains(e.roomId)),
      );
      if (picked == null) return;
      failed.value = null;
      final rooms = r.contact.routes.map((e) => e.roomId).toList();
      final people = ref.read(manualPeopleProvider(session).notifier);
      try {
        if (picked == ChatAction.split) return await people.split(r.contact);
        if (picked == ChatAction.combine) {
          if (!c.mounted) return;
          final other = await go<Contact>(
            c,
            DirectoryPage(
              title: "Combine ${r.contact.name} with",
              session: session,
              // Only other people: group chats never become one person.
              where: (p) =>
                  p.id != r.contact.id &&
                  p.routes.every((e) => direct.contains(e.roomId)),
              onOpen: (p) => Navigator.pop(c, p),
            ),
          );
          if (other != null) await people.combine(r.contact, other);
          return;
        }
        for (final id in rooms) {
          // Read from here: its notifications go too.
          if (picked == ChatAction.read && r.unread > 0) closeNotices(id);
          await switch (picked) {
            ChatAction.pin => session.setFavourite(roomId: id, on: !r.pinned),
            ChatAction.mute => session.setMuted(roomId: id, on: !r.muted),
            ChatAction.low => session.setLowPriority(
              roomId: id,
              on: r.folder != Folder.low,
            ),
            ChatAction.read =>
              r.unread > 0
                  ? session.markRead(roomId: id)
                  : session.markUnread(roomId: id),
            ChatAction.archive => session.setArchived(
              roomId: id,
              on: r.folder != Folder.archive,
            ),
            ChatAction.combine || ChatAction.split => Future<void>.value(),
          };
          // Mark unread flags the newest room only.
          if (picked == ChatAction.read && r.unread == 0) break;
        }
      } on Object {
        if (c.mounted) failed.value = r.contact.id;
      }
    }

    return Scaffold(
      // Search (stock1, 3 search pill): one 48 dp pill holding back, the
      // field and the account button, in place of a stock AppBar.
      appBar: search
          ? AppBar(
              automaticallyImplyLeading: false,
              toolbarHeight: 68,
              titleSpacing: 12,
              title: Container(
                height: 48,
                decoration: BoxDecoration(
                  color: Theme.of(c).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: Row(
                  children: [
                    IconButton(
                      tooltip: "Back",
                      onPressed: () => Navigator.maybePop(c),
                      icon: const Icon(Symbols.arrow_back_rounded, size: 22),
                    ),
                    Expanded(
                      child: TextField(
                        autofocus: true,
                        onChanged: (v) => query.value = v,
                        style: type(
                          16,
                          FontWeight.w400,
                          Theme.of(c).colorScheme.onSurface,
                        ),
                        decoration: const InputDecoration(
                          hintText: "Search conversations",
                          filled: false,
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(vertical: 12),
                          border: InputBorder.none,
                          enabledBorder: InputBorder.none,
                          focusedBorder: InputBorder.none,
                        ),
                      ),
                    ),
                    // Not mocked yet: the toolbar has no avatar (o.png), so
                    // account and settings sit in the search pill.
                    IconButton(
                      tooltip: "Account and Settings",
                      onPressed: () =>
                          _openSettings(c, SettingsPage(session: session)),
                      icon: AccountPhoto(session: session, size: 24),
                    ),
                  ],
                ),
              ),
            )
          : null,
      body: SafeArea(
        child: Stack(
          children: [
            CustomScrollView(
              controller: scroll,
              slivers: [
                if (!search) const SliverToBoxAdapter(child: NewVersionBar()),
                if (search)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final f in ["All", "Archive", "Low", "Bridges"])
                            // Segmented like stock3's choices: tonal
                            // stadiums, no outlines.
                            ChoiceChip(
                              label: Text(f),
                              selected: filter.value == f,
                              showCheckmark: false,
                              side: BorderSide.none,
                              shape: const StadiumBorder(),
                              backgroundColor: Theme.of(c)
                                  .colorScheme
                                  .surfaceContainerHigh,
                              selectedColor: Theme.of(c)
                                  .colorScheme
                                  .secondaryContainer,
                              onSelected: (_) => filter.value = f,
                            ),
                        ],
                      ),
                    ),
                  ),
                if (pins.isNotEmpty) ...[
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 16, 12, 0),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisExtent: 120,
                          ),
                      itemCount: pins.length,
                      itemBuilder: (c, i) {
                        final r = pins[i];
                        final unread = read.value.contains(r.contact.id)
                            ? 0
                            : r.unread;
                        // The tile lifts as a list row, so the menu reads
                        // the same from the grid and the list.
                        final lifted = Padding(
                          padding: const EdgeInsets.only(left: 16, right: 24),
                          child: Row(
                            spacing: 16,
                            children: [
                              Avatar(r.contact, size: 40),
                              Expanded(
                                child: _RowText(
                                  session: session,
                                  roomId: r.latest.roomId,
                                  contactName: r.contact.name,
                                  time: r.latest.time,
                                  preview: r.latest.body,
                                  unread: unread,
                                  delivery: r.latest.delivery,
                                  failed: failed.value == r.contact.id,
                                ),
                              ),
                            ],
                          ),
                        );
                        return Builder(
                          builder: (tile) {
                            void menu() =>
                                unawaited(rowMenu(tile, r, lifted, row: false));
                            return InkWell(
                              borderRadius: BorderRadius.circular(16),
                              onTap: () => pick(r),
                              onLongPress: menu,
                              onSecondaryTap: menu,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                  vertical: 4,
                                ),
                                child: Column(
                                  children: [
                                    Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        Hero(
                                          tag: r.contact.id,
                                          child: Avatar(
                                            r.contact,
                                            size: 64,
                                            active: r.latest.roomId,
                                          ),
                                        ),
                                        if (unread > 0)
                                          Positioned(
                                            top: -2,
                                            right: -2,
                                            child: _Count(unread),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 8),
                                    Text(
                                      pinLabel(
                                        r.contact.name,
                                        direct: r.contact.routes.every(
                                          (route) =>
                                              rooms[route.roomId]?.isDirect ??
                                              false,
                                        ),
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: type(
                                        13,
                                        FontWeight.w500,
                                        Theme.of(c).colorScheme.onSurface,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    // Only new messages from others earn a
                                    // pin a preview line (Parker 12-04).
                                    if (unread > 0 &&
                                        r.latest.delivery == Delivery.received)
                                      Text(
                                        r.latest.body,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        textAlign: TextAlign.center,
                                        style: type(
                                          12,
                                          FontWeight.w400,
                                          muted(c),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Text(
                        "Recent",
                        style: type(14, FontWeight.w500, muted(c)),
                      ),
                    ),
                  ),
                ],
                const SliverToBoxAdapter(child: SizedBox(height: 12)),
                if (!search)
                  SliverToBoxAdapter(child: _HistoryProgress(session)),
                if (visible.isEmpty && pins.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: s.hasError
                        ? const EmptyState(
                            Symbols.error_rounded,
                            "Can't load your chats",
                            "Check the connection; Loom retries on its own.",
                          )
                        : !s.hasValue
                        ? const KnotLoader()
                        : query.value.isNotEmpty
                        ? const EmptyState(
                            Symbols.search_off_rounded,
                            "No matches",
                            "Try a name, a number or words from a message.",
                          )
                        : filter.value == "Archive"
                        ? const EmptyState(
                            Symbols.archive_rounded,
                            "Nothing archived",
                            "Long-press a chat and pick Archive to tuck it here. New messages bring it back.",
                          )
                        : const EmptyState(
                            Symbols.chat_rounded,
                            "No chats yet",
                            "Start one with +, or connect a network in Settings.",
                          ),
                  ),
                SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (c, i) {
                    final r = visible[i];
                    final unread = read.value.contains(r.contact.id)
                        ? 0
                        : r.unread;
                    final server =
                        r.contact.routes.any(
                          (e) =>
                              e.roomId == r.latest.roomId &&
                              serverNetworks.contains(e.network),
                        )
                        ? rooms[r.latest.roomId]?.server
                        : null;
                    final row = _InboxRow(
                      key: ValueKey(r.contact.id),
                      session: session,
                      row: r,
                      unread: unread,
                      preview: server == null
                          ? r.latest.body
                          : "$server · ${r.latest.body}",
                      query: query.value,
                      failed: failed.value == r.contact.id,
                      onTap: () => pick(r),
                      onMenu: (row, lifted) =>
                          unawaited(rowMenu(row, r, lifted)),
                    );
                    final header = headers[i];
                    return header == null
                        ? row
                        : Column(
                            key: ValueKey("group $header"),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [Section(header), row],
                          );
                  },
                ),
                SliverToBoxAdapter(child: SizedBox(height: search ? 16 : 112)),
              ],
            ),
            if (!search) ...[
              // Rows fade under both edges and scroll on under the floating
              // toolbar and FAB, which keep their elevation (M3 FAB and
              // floating toolbar guidelines; Eli 12-05, #155): no solid band
              // hides them above it.
              const ScrollEdgeFade(extent: 16),
              const ScrollEdgeFade(extent: 48, bottom: true),
              Positioned(
                left: 16,
                right: 16,
                bottom: 18,
                child: _Toolbar(
                  selected: filter.value,
                  onSearch: () =>
                      go<void>(c, Inbox(session: session, search: true)),
                  onSelect: (name) {
                    ref.read(preferencesProvider.notifier).tick();
                    if (scroll.hasClients) scroll.jumpTo(0);
                    filter.value = name;
                  },
                  onNewChat: () => directory("New chat"),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<bool>("search", search));
  }
}

/// Unread count: a 20 dp primary pill (desktop9 rows and grid).
class _Count extends StatelessWidget {
  const new(this.n);
  final int n;

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: cs.primary,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        "$n",
        style: type(12, FontWeight.w700, cs.onPrimary).merge(figures),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(IntProperty("n", n));
  }
}

/// One line of text: a message body's line breaks would hide everything
/// after them in a one-line preview.
String _flat(String s) => s.replaceAll(RegExp(r"\s+"), " ").trim();

/// A match deep in a long message starts the preview just before it.
String _snippet(String text, String q) {
  final i = q.isEmpty ? -1 : text.toLowerCase().indexOf(q.toLowerCase());
  return i > 24 ? "…${text.substring(i - 16)}" : text;
}

/// [text] with every case-insensitive match of [q] in bold.
TextSpan _hits(String text, String q, TextStyle style, Color hit) {
  if (q.isEmpty) return TextSpan(text: text, style: style);
  final lower = text.toLowerCase();
  final needle = q.toLowerCase();
  final strong = style.copyWith(fontWeight: FontWeight.w800, color: hit);
  final spans = <TextSpan>[];
  var at = 0;
  for (var i = lower.indexOf(needle); i >= 0; i = lower.indexOf(needle, at)) {
    if (i > at) spans.add(TextSpan(text: text.substring(at, i)));
    spans.add(TextSpan(text: text.substring(i, i + q.length), style: strong));
    at = i + q.length;
  }
  if (at < text.length) spans.add(TextSpan(text: text.substring(at)));
  return TextSpan(style: style, children: spans);
}

/// One chat in the inbox list. It keeps its own pressed state, so pressing a
/// row rebuilds that row, not the whole inbox (#287).
class _InboxRow extends HookWidget {
  const new({
    required this.session,
    required this.row,
    required this.unread,
    required this.preview,
    required this.query,
    required this.failed,
    required this.onTap,
    required this.onMenu,
    super.key,
  });
  final LoomSession session;
  final ThreadRow row;
  final int unread;
  final String preview;
  final String query;
  final bool failed;
  final VoidCallback onTap;

  /// Opens the row menu from [BuildContext] with the lifted row.
  final void Function(BuildContext, Widget lifted) onMenu;

  @override
  Widget build(BuildContext c) {
    final pressed = useState(false);
    final r = row;
    Widget content({required bool hero}) => Padding(
      padding: const EdgeInsets.only(left: 16, right: 24),
      child: Row(
        children: [
          HeroMode(
            enabled: hero,
            child: Hero(
              tag: r.contact.id,
              child: Avatar(r.contact, size: 40, active: r.latest.roomId),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: _RowText(
              session: session,
              roomId: r.latest.roomId,
              contactName: r.contact.name,
              time: r.latest.time,
              preview: preview,
              unread: unread,
              delivery: r.latest.delivery,
              query: query,
              failed: failed,
            ),
          ),
        ],
      ),
    );
    return Listener(
      onPointerDown: (_) => pressed.value = true,
      onPointerUp: (_) => pressed.value = false,
      onPointerCancel: (_) => pressed.value = false,
      child: AnimatedScale(
        scale: pressed.value && !MediaQuery.disableAnimationsOf(c) ? 0.985 : 1,
        duration: motion(c),
        curve: Curves.easeOutBack,
        // M3 two-line list item, per the mocks: 72 dp, 40 dp avatar, 16/24
        // insets; unread is a bold name, a primary time and a primary count
        // badge.
        child: Builder(
          builder: (row) => InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            onLongPress: () => onMenu(row, content(hero: false)),
            onSecondaryTap: () => onMenu(row, content(hero: false)),
            child: SizedBox(height: 72, child: content(hero: true)),
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<ThreadRow>("row", row))
      ..add(IntProperty("unread", unread))
      ..add(StringProperty("preview", preview))
      ..add(StringProperty("query", query))
      ..add(FlagProperty("failed", value: failed, ifTrue: "failed"))
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(
        ObjectFlagProperty<void Function(BuildContext, Widget)>.has(
          "onMenu",
          onMenu,
        ),
      );
  }
}

/// A chat row's name, time and preview. It watches its own room's name, so
/// a rename rebuilds this row, not the inbox.
class _RowText extends ConsumerWidget {
  const new({
    required this.session,
    required this.roomId,
    required this.contactName,
    required this.time,
    required this.preview,
    required this.unread,
    this.delivery = Delivery.received,
    this.query = "",
    this.failed = false,
  });
  final LoomSession session;
  final String roomId;

  /// The name shown until the room has its own.
  final String contactName;
  final DateTime time;
  final String preview;
  final int unread;

  /// The latest message's state: yours lead with "You:" and a tick, two
  /// once someone has read it (only networks with receipts send one).
  final Delivery delivery;

  /// Search text: matches in the name and preview are bold, so it is
  /// obvious why a row is listed.
  final String query;

  /// A pin, mute or other menu change didn't save: the preview line says so.
  final bool failed;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final name = ref.watch(roomNameProvider(session, roomId)) ?? contactName;
    final cs = Theme.of(c).colorScheme;
    final bold = unread > 0;
    final own = delivery != Delivery.received && delivery != Delivery.system;
    final shown = own ? "You: $preview" : preview;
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
                _hits(
                  name,
                  query,
                  type(
                    16,
                    bold ? FontWeight.w700 : FontWeight.w500,
                    cs.onSurface,
                  ).copyWith(letterSpacing: .15),
                  cs.primary,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: 8),
            Ago(
              time,
              style: type(
                12,
                bold ? FontWeight.w600 : FontWeight.w400,
                bold ? cs.primary : cs.onSurfaceVariant,
              ).merge(figures),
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
              if (own && preview.trim().isNotEmpty) ...[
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
              Expanded(
                // A row still filling its preview gets a skeleton line.
                child: preview.trim().isEmpty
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
                        query.isEmpty
                            ? bodySpan(
                                _flat(shown),
                                type(
                                  14,
                                  FontWeight.w400,
                                  bold ? cs.onSurface : cs.onSurfaceVariant,
                                ).copyWith(letterSpacing: .25),
                                link: bold ? cs.onSurface : cs.onSurfaceVariant,
                              )
                            : _hits(
                                _snippet(_flat(previewOf(shown)), query),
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
              if (bold) ...[const SizedBox(width: 8), _Count(unread)],
            ],
          ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(StringProperty("roomId", roomId))
      ..add(StringProperty("contactName", contactName))
      ..add(DiagnosticsProperty<DateTime>("time", time))
      ..add(StringProperty("preview", preview))
      ..add(IntProperty("unread", unread))
      ..add(EnumProperty<Delivery>("delivery", delivery))
      ..add(StringProperty("query", query))
      ..add(FlagProperty("failed", value: failed, ifTrue: "failed"));
  }
}

/// The inbox's M3 floating toolbar (locked 12-02 18:41, mock o.png): search,
/// a divider, then fixed window slots (selected 112 dp with its label, others
/// 42 dp), and a separate 52 dp New chat FAB. Agents is off by default.
class _Toolbar extends StatelessWidget {
  const new({
    required this.selected,
    required this.onSearch,
    required this.onSelect,
    required this.onNewChat,
  });
  final String selected;
  final VoidCallback onSearch;
  final ValueChanged<String> onSelect;
  final VoidCallback onNewChat;

  static const List<(String, IconData)> _windows = [
    ("Chats", Symbols.chat_bubble_rounded),
    ("Channels", Symbols.tag_rounded),
  ];

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    const shadow = [
      BoxShadow(color: Color(0x99000000), blurRadius: 8, offset: Offset(0, 2)),
    ];
    return SizedBox(
      height: 52,
      child: Row(
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: cs.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(26),
              boxShadow: shadow,
            ),
            child: Padding(
              // 7 dp all round: a 52 dp pill like the FAB, per desktop9.
              padding: const EdgeInsets.all(7),
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 38,
                    child: IconButton(
                      tooltip: "Search",
                      padding: EdgeInsets.zero,
                      color: cs.onSurfaceVariant,
                      onPressed: onSearch,
                      icon: const Icon(Symbols.search_rounded, size: 21),
                    ),
                  ),
                  Container(
                    width: 1,
                    height: 24,
                    margin: const EdgeInsets.symmetric(horizontal: 5),
                    color: cs.outlineVariant,
                  ),
                  for (final (name, icon) in _windows)
                    Padding(
                      padding: const EdgeInsets.only(right: 3),
                      child: Semantics(
                        button: true,
                        selected: name == selected,
                        label: name,
                        child: Tooltip(
                          message: name,
                          child: InkWell(
                            borderRadius: BorderRadius.circular(19),
                            onTap: () => onSelect(name),
                            child: AnimatedContainer(
                              duration: motion(c),
                              curve: Curves.easeOutCubic,
                              width: name == selected ? 112 : 42,
                              height: 38,
                              decoration: BoxDecoration(
                                color: name == selected
                                    ? cs.secondaryContainer
                                    : Colors.transparent,
                                borderRadius: BorderRadius.circular(19),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  Icon(
                                    icon,
                                    size: 21,
                                    fill: name == selected ? 1 : 0,
                                    color: name == selected
                                        ? cs.onSecondaryContainer
                                        : cs.onSurfaceVariant,
                                  ),
                                  if (name == selected) ...[
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        name,
                                        maxLines: 1,
                                        overflow: TextOverflow.clip,
                                        style: type(
                                          14,
                                          FontWeight.w600,
                                          cs.onSecondaryContainer,
                                        ),
                                      ),
                                    ),
                                  ],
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
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("selected", selected))
      ..add(ObjectFlagProperty<VoidCallback>.has("onSearch", onSearch))
      ..add(ObjectFlagProperty<ValueChanged<String>>.has("onSelect", onSelect))
      ..add(ObjectFlagProperty<VoidCallback>.has("onNewChat", onNewChat));
  }
}

class DirectoryPage extends HookConsumerWidget {
  const new({
    required this.title,
    required this.session,
    required this.onOpen,
    super.key,
    this.settings,
    this.where,
  });
  final Widget? settings;
  final String title;
  final LoomSession session;
  final ValueChanged<Contact> onOpen;

  /// Narrows the list, as for the Combine picker.
  final bool Function(Contact)? where;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final query = useState("");
    final matches =
        ref
            .watch(contactsProvider(session))
            .where(
              (p) =>
                  p.kind == Kind.chats &&
                  (where?.call(p) ?? true) &&
                  [p.name, ...p.routes.map((r) => r.handle)].any(
                    (s) => s.toLowerCase().contains(query.value.toLowerCase()),
                  ),
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (settings != null)
            IconButton(
              tooltip: "Settings",
              icon: const Icon(Symbols.tune_rounded),
              onPressed: () => _openSettings(c, settings!),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Text(title, style: type(38, FontWeight.w500)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                onChanged: (v) => query.value = v,
                decoration: const InputDecoration(
                  prefixIcon: Icon(Symbols.search_rounded, size: 19),
                  hintText: "Name or handle",
                ),
              ),
            ),
            Section("Contacts", detail: "${matches.length}"),
            for (final p in matches)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 6,
                ),
                leading: Avatar(p, size: 44),
                title: Text(p.name, style: type(17, FontWeight.w500)),
                subtitle: Text(
                  p.routes.map((r) => r.network.label).join("  ·  "),
                  style: type(13, FontWeight.w400, muted(c)),
                ),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () {
                  FocusScope.of(c).unfocus();
                  onOpen(p);
                },
              ),
            if (matches.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text("No matching contacts."),
              ),
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("title", title))
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(ObjectFlagProperty<ValueChanged<Contact>>.has("onOpen", onOpen))
      ..add(ObjectFlagProperty<bool Function(Contact)?>.has("where", where));
  }
}

void _openSettings(BuildContext c, Widget page) {
  if (GoRouter.maybeOf(c) case final router?) {
    router.go("/settings");
  } else {
    unawaited(go<void>(c, page));
  }
}

/// Reports explicit history recovery; opening the inbox never paginates rooms.
class _HistoryProgress extends HookWidget {
  const new(this.session);
  final LoomSession session;

  @override
  Widget build(BuildContext c) {
    final s = session;
    if (s is! LiveSession) return const SizedBox.shrink();
    final history = useStream(
      useMemoized(
        () => Stream.periodic(
          const Duration(seconds: 1),
          (_) => s.resolved?.historyProgress(),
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
