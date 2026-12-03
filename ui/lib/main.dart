// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'style.dart';
import 'mock.dart';
import 'providers.dart';
import 'conversation.dart';
import 'account.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final settings = await SharedPreferences.getInstance();
  runApp(
    ProviderScope(
      overrides: [deviceSettingsProvider.overrideWithValue(settings)],
      child: const LoomApp(),
    ),
  );
}

class LoomApp extends ConsumerWidget {
  const LoomApp({super.key});
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final account = ref.watch(accountProvider), session = account.value;
    final actions = ref.read(accountProvider.notifier);
    return MaterialApp(
      key: ObjectKey(session),
      debugShowCheckedModeBanner: false,
      title: 'Loom',
      theme: theme(false),
      darkTheme: theme(true),
      themeMode: ref.watch(preferencesProvider).night
          ? ThemeMode.dark
          : ThemeMode.light,
      home: account.isLoading
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : session == null
          ? LoginPage(
              live: true,
              initialError: account.hasError
                  ? 'Could not restore this device session.'
                  : null,
              onSession: actions.replace,
              onPreview: actions.preview,
            )
          : Inbox(session: session),
    );
  }
}

class Inbox extends ConsumerStatefulWidget {
  final LoomSession session;
  final bool search;
  const Inbox({super.key, required this.session, this.search = false});
  @override
  ConsumerState<Inbox> createState() => _InboxState();
}

class _InboxState extends ConsumerState<Inbox> {
  late String filter = widget.search ? 'All' : 'Chats';
  String query = '';
  String? pressed;
  final scroll = ScrollController();
  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  final read = <String>{}; // Local to the fixture session; no receipt is sent.
  void open(Contact p, {String? room}) {
    if (widget.session is MockLoom) setState(() => read.add(p.id));
    ref.read(preferencesProvider.notifier).tick();
    go(
      context,
      Conversation(
        session: widget.session,
        person: p,
        initialRoom: room,
        tick: ref.read(preferencesProvider.notifier).tick,
      ),
    );
  }

  void directory(String title) {
    go(
      context,
      DirectoryPage(
        title: title,
        session: widget.session,
        settings: SettingsPage(session: widget.session),
        onOpen: (p) => open(p),
      ),
    );
  }

  @override
  Widget build(BuildContext c) {
    final s = ref.watch(
      inboxRowsProvider(
        widget.session,
        all: !widget.search && filter == 'Chats',
      ),
    );
    final showServers = ref
        .watch(networkOptionsProvider(Network.discord))
        .contains(NetworkOption.servers);
    final data = s.value ?? [];
    final visible = data
        .where(
          (r) =>
              (widget.search && filter == 'All' ||
                  r.folder ==
                      (filter == 'Archive'
                          ? Folder.archive
                          : filter == 'Low'
                          ? Folder.low
                          : Folder.inbox)) &&
              (widget.search || r.contact.kind.name == filter.toLowerCase()) &&
              (r.contact.name.toLowerCase().contains(query.toLowerCase()) ||
                  r.latest.body.toLowerCase().contains(query.toLowerCase())),
        )
        .toList();
    final pins = !widget.search
        ? visible.where((r) => r.pinned).take(6).toList()
        : <ThreadRow>[];
    visible.removeWhere(pins.contains);
    void pick(ThreadRow r) {
      open(r.contact, room: r.latest.roomId);
    }

    return Scaffold(
      appBar: widget.search
          ? AppBar(
              title: TextField(
                autofocus: true,
                onChanged: (v) => setState(() => query = v),
                decoration: const InputDecoration(
                  hintText: 'Search conversations',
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
                if (widget.search)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: Wrap(
                        spacing: 8,
                        children: [
                          for (final f in ['All', 'Archive', 'Low'])
                            ChoiceChip(
                              label: Text(f),
                              selected: filter == f,
                              showCheckmark: false,
                              onSelected: (_) => setState(() => filter = f),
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
                                                    read.contains(
                                                          r.contact.id,
                                                        ) ||
                                                        r.unread == 0
                                                    ? null
                                                    : r.latest.roomId,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              r.contact.name.split(' ').first,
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
                            ? 'Could not load inbox.'
                            : s.hasValue
                            ? (query.isEmpty
                                  ? 'All caught up.'
                                  : 'No matching conversations.')
                            : 'Loading inbox…',
                      ),
                    ),
                  ),
                SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (c, i) {
                    final r = visible[i],
                        net = r.contact.routes
                            .firstWhere((e) => e.roomId == r.latest.roomId)
                            .network;
                    final unread = read.contains(r.contact.id) ? 0 : r.unread;
                    final server = showServers && widget.session is MockLoom
                        ? MockLoom.servers[r.latest.roomId]
                        : null;
                    return Listener(
                      key: ValueKey(r.contact.id),
                      onPointerDown: (_) =>
                          setState(() => pressed = r.contact.id),
                      onPointerUp: (_) => setState(() => pressed = null),
                      onPointerCancel: (_) => setState(() => pressed = null),
                      child: AnimatedScale(
                        scale:
                            pressed == r.contact.id &&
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
                              Text(
                                DateUtils.isSameDay(
                                      r.latest.time,
                                      DateTime.now(),
                                    )
                                    ? clock(r.latest.time)
                                    : DateUtils.isSameDay(
                                        r.latest.time,
                                        DateTime.now().subtract(
                                          const Duration(days: 1),
                                        ),
                                      )
                                    ? 'Yesterday'
                                    : r.latest.time.millisecondsSinceEpoch == 0
                                    ? ''
                                    : MaterialLocalizations.of(c)
                                          .formatShortMonthDay(r.latest.time),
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
                                        : '$server · ${r.latest.body}',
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
                                      '$unread',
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
                  child: SizedBox(height: widget.search ? 16 : 80),
                ),
              ],
            ),
            if (!widget.search)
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
            if (!widget.search)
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
                          tooltip: 'Account and Settings',
                          style: IconButton.styleFrom(
                            padding: const EdgeInsets.all(4),
                            side: const BorderSide(color: blue, width: 2),
                            backgroundColor: Theme.of(c)
                                .scaffoldBackgroundColor,
                          ),
                          onPressed: () =>
                              go(c, SettingsPage(session: widget.session)),
                          icon: CircleAvatar(
                            radius: 18,
                            backgroundColor: plate(c),
                            backgroundImage: widget.session is MockLoom
                                ? const AssetImage('assets/avatars/account.jpg')
                                : null,
                            child: widget.session is MockLoom
                                ? null
                                : Text(
                                    widget.session
                                        .userId()
                                        .replaceFirst('@', '')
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
                                  alignment: Alignment(switch (filter) {
                                    'Channels' => 0,
                                    'Agents' => 1,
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
                                      ('Chats', Symbols.chat_bubble_rounded),
                                      ('Channels', Symbols.tag_rounded),
                                      ('Agents', Symbols.smart_toy_rounded),
                                    ])
                                      Expanded(
                                        child: Tooltip(
                                          message: name,
                                          child: Semantics(
                                            button: true,
                                            selected: name == filter,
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
                                                setState(() => filter = name);
                                              },
                                              child: Center(
                                                child: name == filter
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
                          tooltip: 'Search',
                          style: IconButton.styleFrom(
                            backgroundColor: const Color(0xff1f1f22),
                            foregroundColor: chipPaper,
                          ),
                          onPressed: () => go(
                            c,
                            Inbox(session: widget.session, search: true),
                          ),
                          icon: const Icon(Symbols.search_rounded),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox.square(
                        dimension: 44,
                        child: FloatingActionButton(
                          tooltip: 'New chat',
                          backgroundColor: blue,
                          foregroundColor: Colors.white,
                          shape: const CircleBorder(),
                          onPressed: () => directory('New chat'),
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
}

class DirectoryPage extends ConsumerStatefulWidget {
  final Widget? settings;
  final String title;
  final LoomSession session;
  final ValueChanged<Contact> onOpen;
  const DirectoryPage({
    super.key,
    required this.title,
    this.settings,
    required this.session,
    required this.onOpen,
  });
  @override
  ConsumerState<DirectoryPage> createState() => _DirectoryPageState();
}

class _DirectoryPageState extends ConsumerState<DirectoryPage> {
  String query = '';
  @override
  Widget build(BuildContext c) {
    final matches =
        ref
            .watch(contactsProvider(widget.session))
            .where(
              (p) =>
                  p.kind == Kind.chats &&
                  [
                    p.name,
                    ...p.routes.map((r) => r.handle),
                  ].any((s) => s.toLowerCase().contains(query.toLowerCase())),
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    return Scaffold(
      appBar: AppBar(
        actions: [
          if (widget.settings != null)
            IconButton(
              tooltip: 'Settings',
              icon: const Icon(Symbols.tune_rounded),
              onPressed: () => go(c, widget.settings!),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
              child: Text(widget.title, style: type(38, FontWeight.w500)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: TextField(
                onChanged: (v) => setState(() => query = v),
                decoration: const InputDecoration(
                  prefixIcon: Icon(Symbols.search_rounded, size: 19),
                  hintText: 'Name or handle',
                ),
              ),
            ),
            Section('Contacts', detail: '${matches.length}'),
            for (final p in matches)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 6,
                ),
                leading: Avatar(p, size: 44),
                title: Text(p.name, style: type(17, FontWeight.w500)),
                subtitle: Text(
                  p.routes.map((r) => r.network.label).join('  ·  '),
                  style: type(13, FontWeight.w400, muted(c)),
                ),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () {
                  FocusScope.of(c).unfocus();
                  widget.onOpen(p);
                },
              ),
            if (matches.isEmpty)
              const Padding(
                padding: EdgeInsets.all(20),
                child: Text('No matching contacts.'),
              ),
          ],
        ),
      ),
    );
  }
}
