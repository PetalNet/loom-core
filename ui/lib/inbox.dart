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
                    final net = r.contact.routes
                        .firstWhere((e) => e.roomId == r.latest.roomId)
                        .network;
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
                        child: ListTile(
                          onTap: () => pick(r),
                          minTileHeight: 80,
                          minVerticalPadding: 8,
                          horizontalTitleGap: 9,
                          contentPadding: const EdgeInsets.only(
                            left: 23,
                            right: 16,
                          ),
                          leading: Hero(
                            tag: r.contact.id,
                            child: Avatar(
                              r.contact,
                              size: 48,
                              active: unread > 0 ? r.latest.roomId : null,
                            ),
                          ),
                          title: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  r.contact.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(c).textTheme.bodyLarge!
                                      .copyWith(
                                        fontWeight: unread > 0
                                            ? FontWeight.w600
                                            : FontWeight.w500,
                                      ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Ago(
                                r.latest.time,
                                style: type(
                                  13,
                                  FontWeight.w400,
                                  muted(c),
                                ).merge(figures),
                              ),
                            ],
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    server == null
                                        ? r.latest.body
                                        : "$server · ${r.latest.body}",
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(c).textTheme.bodyMedium!
                                        .copyWith(
                                          height: 1.35,
                                          color: unread > 0
                                              ? Theme.of(c)
                                                    .colorScheme
                                                    .onSurface
                                              : muted(c),
                                          fontWeight: unread > 0
                                              ? FontWeight.w500
                                              : FontWeight.w400,
                                        ),
                                  ),
                                ),
                                if (unread > 0)
                                  Container(
                                    margin: const EdgeInsets.only(left: 8),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: dye(net),
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      "$unread",
                                      style: type(
                                        12,
                                        FontWeight.w400,
                                        Colors.white,
                                      ).merge(figures),
                                    ),
                                  ),
                              ],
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
            if (!search)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 68,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [
                          Theme.of(c).scaffoldBackgroundColor
                              .withValues(alpha: 0),
                          Theme.of(c).scaffoldBackgroundColor,
                        ],
                        stops: const [0, .65],
                      ),
                    ),
                  ),
                ),
              ),
            if (!search)
              Positioned(
                left: 12,
                right: 12,
                bottom: 8,
                child: SizedBox(
                  height: 44,
                  child: Row(
                    children: [
                      SizedBox.square(
                        dimension: 44,
                        child: IconButton(
                          tooltip: "Account and Settings",
                          style: IconButton.styleFrom(
                            padding: const EdgeInsets.all(4),
                            side: const BorderSide(color: blue, width: 2),
                            backgroundColor: Theme.of(c)
                                .scaffoldBackgroundColor,
                          ),
                          onPressed: () =>
                              go<void>(c, SettingsPage(session: session)),
                          icon: CircleAvatar(
                            radius: 18,
                            backgroundColor: plate(c),
                            backgroundImage: session is MockLoom
                                ? const AssetImage("assets/avatars/account.jpg")
                                : null,
                            child: session is MockLoom
                                ? null
                                : Text(
                                    session
                                        .userId()
                                        .replaceFirst("@", "")
                                        .characters
                                        .take(1)
                                        .toString()
                                        .toUpperCase(),
                                    style: type(16, FontWeight.w600),
                                  ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Material(
                          color: const Color(0xff1f1f22),
                          shape: const StadiumBorder(),
                          child: Padding(
                            padding: const EdgeInsets.all(3),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                AnimatedAlign(
                                  alignment: Alignment(switch (filter.value) {
                                    "Channels" => 0,
                                    "Agents" => 1,
                                    _ => -1,
                                  }, 0),
                                  duration: motion(c),
                                  curve: Curves.easeOutCubic,
                                  child: const FractionallySizedBox(
                                    widthFactor: 1 / 3,
                                    heightFactor: 1,
                                    child: DecoratedBox(
                                      decoration: ShapeDecoration(
                                        color: chipPaper,
                                        shape: StadiumBorder(),
                                      ),
                                    ),
                                  ),
                                ),
                                Row(
                                  children: [
                                    for (final (name, icon) in const [
                                      ("Chats", Symbols.chat_bubble_rounded),
                                      ("Channels", Symbols.tag_rounded),
                                      ("Agents", Symbols.smart_toy_rounded),
                                    ])
                                      Expanded(
                                        child: Tooltip(
                                          message: name,
                                          child: Semantics(
                                            button: true,
                                            selected: name == filter.value,
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(24),
                                              onTap: () {
                                                ref
                                                    .read(
                                                      preferencesProvider
                                                          .notifier,
                                                    )
                                                    .tick();
                                                scroll.jumpTo(0);
                                                filter.value = name;
                                              },
                                              child: Center(
                                                child: name == filter.value
                                                    ? FittedBox(
                                                        fit: BoxFit.scaleDown,
                                                        child: Row(
                                                          mainAxisSize:
                                                              MainAxisSize.min,
                                                          children: [
                                                            Icon(
                                                              icon,
                                                              color: chipInk,
                                                              size: 18,
                                                            ),
                                                            const SizedBox(
                                                              width: 3,
                                                            ),
                                                            Text(
                                                              name,
                                                              style: type(
                                                                12,
                                                                FontWeight.w600,
                                                                chipInk,
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                      )
                                                    : Icon(
                                                        icon,
                                                        color: const Color(
                                                          0xffbbbbbb,
                                                        ),
                                                        size: 22,
                                                      ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox.square(
                        dimension: 44,
                        child: IconButton.filled(
                          tooltip: "Search",
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xff1f1f22),
                            foregroundColor: chipPaper,
                          ),
                          onPressed: () => go<void>(
                            c,
                            Inbox(session: session, search: true),
                          ),
                          icon: const Icon(Symbols.search_rounded),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox.square(
                        dimension: 44,
                        child: FloatingActionButton(
                          tooltip: "New chat",
                          backgroundColor: blue,
                          foregroundColor: Colors.white,
                          shape: const CircleBorder(),
                          onPressed: () => directory("New chat"),
                          child: const Icon(Symbols.edit_square_rounded),
                        ),
                      ),
                    ],
                  ),
                ),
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
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<bool>("search", search));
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
