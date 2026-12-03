// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import "dart:async";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "account.dart";
import "ago.dart";
import "conversation.dart";
import "mock.dart";
import "providers.dart";
import "shell.dart";
import "style.dart";

/// Rooms whose preview this process already asked the core to fetch.
final _filling = <String>{};

class Inbox extends HookConsumerWidget {
  const new({required this.session, super.key, this.search = false});
  final LoomSession session;
  final bool search;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final filter = useState(search ? "All" : "Chats");
    final query = useState("");
    final pressed = useState<String?>(null);
    final scroll = useScrollController();
    // Local to the fixture session; no receipt is sent.
    final read = useState<ISet<String>>(const ISetConst({}));
    void open(Contact p, {String? room}) {
      if (session is MockLoom) read.value = read.value.add(p.id);
      ref.read(preferencesProvider.notifier).tick();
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
      inboxRowsProvider(
        session,
        all: !search && filter.value == "Chats",
      ),
    );
    final showServers = ref
        .watch(networkOptionsProvider(Network.discord))
        .contains(NetworkOption.servers);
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
                          : Folder.inbox)) &&
              (search || r.contact.kind.name == filter.value.toLowerCase()) &&
              (r.contact.name.toLowerCase().contains(
                    query.value.toLowerCase(),
                  ) ||
                  r.latest.body.toLowerCase().contains(
                    query.value.toLowerCase(),
                  )),
        )
        .toList();
    final pins = !search
        ? visible.where((r) => r.pinned).take(6).toList()
        : <ThreadRow>[];
    visible.removeWhere(pins.contains);
    void pick(ThreadRow r) {
      open(r.contact, room: r.latest.roomId);
    }

    return Scaffold(
      appBar: search
          ? AppBar(
              title: TextField(
                autofocus: true,
                onChanged: (v) => query.value = v,
                decoration: const InputDecoration(
                  hintText: "Search conversations",
                  border: InputBorder.none,
                ),
              ),
              // Not mocked yet: the toolbar has no avatar (o.png), so account
              // and settings sit here as a plain placeholder.
              actions: [
                IconButton(
                  tooltip: "Account and Settings",
                  onPressed: () => go<void>(c, SettingsPage(session: session)),
                  icon: const Icon(Symbols.account_circle_rounded),
                ),
              ],
            )
          : null,
      body: SafeArea(
        child: Stack(
          children: [
            CustomScrollView(
              controller: scroll,
              slivers: [
                if (search)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final f in ["All", "Archive", "Low"])
                            ChoiceChip(
                              label: Text(f),
                              selected: filter.value == f,
                              showCheckmark: false,
                              onSelected: (_) => filter.value = f,
                            ),
                        ],
                      ),
                    ),
                  ),
                if (pins.isNotEmpty)
                  SliverToBoxAdapter(
                    child: Column(
                      children: [
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: LayoutBuilder(
                            builder: (_, bounds) => Wrap(
                              runSpacing: 4,
                              children: [
                                for (final r in pins)
                                  SizedBox(
                                    width: bounds.maxWidth / 3,
                                    child: InkWell(
                                      onTap: () => pick(r),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 6,
                                        ),
                                        child: Column(
                                          children: [
                                            Hero(
                                              tag: r.contact.id,
                                              child: Avatar(
                                                r.contact,
                                                size: 72,
                                                active:
                                                    read.value.contains(
                                                          r.contact.id,
                                                        ) ||
                                                        r.unread == 0
                                                    ? null
                                                    : r.latest.roomId,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              r.contact.name.split(" ").first,
                                              style: type(15, FontWeight.w600),
                                            ),
                                            const SizedBox(height: 5),
                                            Container(
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 4,
                                                  ),
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 7,
                                                    vertical: 4,
                                                  ),
                                              decoration: BoxDecoration(
                                                color: plate(c),
                                                borderRadius:
                                                    BorderRadius.circular(12),
                                              ),
                                              child: Text(
                                                r.latest.body,
                                                maxLines: 2,
                                                textAlign: TextAlign.center,
                                                overflow: TextOverflow.ellipsis,
                                                style: type(
                                                  11,
                                                  FontWeight.w400,
                                                  muted(c),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SliverToBoxAdapter(child: SizedBox(height: 12)),
                if (visible.isEmpty)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        s.hasError
                            ? "Could not load inbox."
                            : s.hasValue
                            ? (query.value.isEmpty
                                  ? "All caught up."
                                  : "No matching conversations.")
                            : "Loading inbox…",
                      ),
                    ),
                  ),
                SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (c, i) {
                    final r = visible[i];
                    // Rows build as they scroll on screen: fetch a preview
                    // for rooms the first sync left without one.
                    if (r.latest.time.millisecondsSinceEpoch == 0) {
                      for (final e in r.contact.routes) {
                        if (_filling.add(e.roomId)) {
                          unawaited(
                            session
                                .fillPreview(roomId: e.roomId)
                                .catchError((Object _) {}),
                          );
                        }
                      }
                    }
                    final unread = read.value.contains(r.contact.id)
                        ? 0
                        : r.unread;
                    final server = showServers && session is MockLoom
                        ? MockLoom.servers[r.latest.roomId]
                        : null;
                    return Listener(
                      key: ValueKey(r.contact.id),
                      onPointerDown: (_) => pressed.value = r.contact.id,
                      onPointerUp: (_) => pressed.value = null,
                      onPointerCancel: (_) => pressed.value = null,
                      child: AnimatedScale(
                        scale:
                            pressed.value == r.contact.id &&
                                !MediaQuery.disableAnimationsOf(c)
                            ? 0.985
                            : 1,
                        duration: motion(c),
                        curve: Curves.easeOutBack,
                        // M3 two-line list item, per the mocks: 72 dp, 40 dp
                        // avatar, 16/24 insets; unread is a bold name, a
                        // primary time and a primary count badge.
                        child: InkWell(
                          onTap: () => pick(r),
                          child: SizedBox(
                            height: 72,
                            child: Padding(
                              padding: const EdgeInsets.only(
                                left: 16,
                                right: 24,
                              ),
                              child: Row(
                                children: [
                                  Hero(
                                    tag: r.contact.id,
                                    child: Avatar(
                                      r.contact,
                                      size: 40,
                                      active: r.latest.roomId,
                                    ),
                                  ),
                                  const SizedBox(width: 16),
                                  Expanded(
                                    child: _RowText(
                                      name: r.contact.name,
                                      time: r.latest.time,
                                      preview: server == null
                                          ? r.latest.body
                                          : "$server · ${r.latest.body}",
                                      unread: unread,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                SliverToBoxAdapter(
                  child: SizedBox(height: search ? 16 : 80),
                ),
              ],
            ),
            if (!search) ...[
              // A solid band behind the floating toolbar (mock o.png and
              // desktop9), so rows never show through under it.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 88,
                child: IgnorePointer(
                  child: ColoredBox(
                    color: Theme.of(c).scaffoldBackgroundColor,
                  ),
                ),
              ),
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

class _RowText extends StatelessWidget {
  const new({
    required this.name,
    required this.time,
    required this.preview,
    required this.unread,
  });
  final String name;
  final DateTime time;
  final String preview;
  final int unread;

  @override
  Widget build(BuildContext c) {
    final cs = Theme.of(c).colorScheme;
    final bold = unread > 0;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type(
                  16,
                  bold ? FontWeight.w700 : FontWeight.w500,
                  cs.onSurface,
                ).copyWith(letterSpacing: .15),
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
        Row(
          children: [
            Expanded(
              child: Text(
                preview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type(
                  14,
                  FontWeight.w400,
                  bold ? cs.onSurface : cs.onSurfaceVariant,
                ).copyWith(letterSpacing: .25),
              ),
            ),
            if (bold) ...[
              const SizedBox(width: 8),
              Container(
                constraints: const BoxConstraints(minWidth: 20),
                height: 20,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cs.primary,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  "$unread",
                  style: type(12, FontWeight.w700, cs.onPrimary).merge(figures),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("name", name))
      ..add(DiagnosticsProperty<DateTime>("time", time))
      ..add(StringProperty("preview", preview))
      ..add(IntProperty("unread", unread));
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
              padding: const EdgeInsets.symmetric(horizontal: 7),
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
  });
  final Widget? settings;
  final String title;
  final LoomSession session;
  final ValueChanged<Contact> onOpen;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final query = useState("");
    final matches =
        ref
            .watch(contactsProvider(session))
            .where(
              (p) =>
                  p.kind == Kind.chats &&
                  [
                    p.name,
                    ...p.routes.map((r) => r.handle),
                  ].any(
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
              onPressed: () => go<void>(c, settings!),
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
      ..add(
        ObjectFlagProperty<ValueChanged<Contact>>.has("onOpen", onOpen),
      );
  }
}
