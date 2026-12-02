// Inbox ListTile adapted from OpenBubbles / BlueBubbles CupertinoConversationTile
// (Apache-2.0). Loom supplies merged rows, badge fan and unread tint; see third_party/openbubbles/NOTICE.
import 'dart:async';

import 'package:flutter/services.dart';

import 'style.dart';
import 'mock.dart';
import 'live.dart';
import 'conversation.dart';
import 'account.dart';

void main() {
  LucideIcons.forceCompileTimeTreeShaking();
  runApp(const LoomApp());
}

class LoomApp extends StatefulWidget {
  const LoomApp({super.key});
  @override
  State<LoomApp> createState() => _LoomAppState();
}

class _LoomAppState extends State<LoomApp> {
  final demo = MockLoom();
  LoomSession? session;
  final liveBook = PeopleBook([], {}, {}, fromRooms: true);
  bool booting = true;
  String? bootError;
  @override
  void initState() {
    super.initState();
    boot();
  }

  Future<void> boot() async {
    try {
      final s = await LiveSession.restore();
      if (mounted) setState(() => session = s);
    } catch (_) {
      if (mounted) {
        setState(() => bootError = 'Could not restore this device session.');
      }
    } finally {
      if (mounted) setState(() => booting = false);
    }
  }

  final prefs = Preferences();
  @override
  void dispose() {
    prefs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: prefs,
    builder: (c, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Loom',
      theme: theme(false),
      darkTheme: theme(true),
      themeMode: prefs.night ? ThemeMode.dark : ThemeMode.light,
      home: booting
          ? const Scaffold(body: Center(child: CircularProgressIndicator()))
          : session == null
          ? LoginPage(
              live: true,
              initialError: bootError,
              onSession: (s) => setState(() => session = s),
              onPreview: () => setState(() => session = demo),
            )
          : Inbox(
              key: ObjectKey(session),
              session: session!,
              people: session is MockLoom
                  ? (session as MockLoom).book
                  : liveBook,
              prefs: prefs,
              onLogin: (s) => setState(() => session = s),
            ),
    ),
  );
}

class Preferences extends ChangeNotifier {
  bool night = true, haptics = true;
  void themeMode(bool v) {
    night = v;
    notifyListeners();
  }

  void tactile(bool v) {
    haptics = v;
    notifyListeners();
  }

  void tick() {
    if (haptics) HapticFeedback.selectionClick();
  }
}

class Inbox extends StatefulWidget {
  final LoomSession session;
  final PeopleBook people;
  final Preferences prefs;
  final ValueChanged<LoomSession> onLogin;
  const Inbox({
    super.key,
    required this.session,
    required this.people,
    required this.prefs,
    required this.onLogin,
  });
  @override
  State<Inbox> createState() => _InboxState();
}

class _InboxState extends State<Inbox> {
  late final Stream<List<ThreadRow>> rows = Stream.multi((sink) {
    StreamSubscription<List<ThreadRow>>? rooms;
    final sync = widget.session.startSync().listen((state) {
      if (state == 'running') {
        rooms ??= widget.people
            .inbox(widget.session)
            .listen(sink.add, onError: sink.addError);
      }
      if (state.startsWith('error:') || state == 'terminated') {
        sink.addError(StateError(state));
      }
    }, onError: sink.addError);
    sink.onCancel = () async {
      await sync.cancel();
      await rooms?.cancel();
    };
  });
  String filter = 'All', query = '';
  String? pressed;
  bool searching = false;
  final read = <String>{}; // Local to the fixture session; no receipt is sent.
  void open(Contact p, {String? room}) {
    if (widget.session is MockLoom) setState(() => read.add(p.id));
    widget.prefs.tick();
    go(
      context,
      Conversation(
        session: widget.session,
        people: widget.people,
        person: p,
        initialRoom: room,
        tick: widget.prefs.tick,
      ),
    );
  }

  void directory(String title) {
    go(
      context,
      DirectoryPage(
        title: title,
        people: widget.people,
        settings: SettingsPage(
          prefs: widget.prefs,
          session: widget.session,
          onLogin: widget.onLogin,
        ),
        onOpen: (p) => open(p),
      ),
    );
  }

  @override
  Widget build(BuildContext c) => StreamBuilder(
    stream: rows,
    builder: (c, s) {
      final data = s.data ?? [];
      final visible = data
          .where(
            (r) =>
                r.folder ==
                    (filter == 'Archive'
                        ? Folder.archive
                        : filter == 'Low'
                        ? Folder.low
                        : Folder.inbox) &&
                (['All', 'Archive', 'Low'].contains(filter) ||
                    r.contact.kind.name == filter.toLowerCase()) &&
                (r.contact.name.toLowerCase().contains(query.toLowerCase()) ||
                    r.latest.body.toLowerCase().contains(query.toLowerCase())),
          )
          .toList();
      final pins = filter == 'All' && query.isEmpty
          ? visible.where((r) => r.pinned).toList()
          : <ThreadRow>[];
      visible.removeWhere(pins.contains);
      void pick(ThreadRow r) {
        open(r.contact, room: r.latest.roomId);
      }

      return Scaffold(
        body: SafeArea(
          top: false,
          child: CustomScrollView(
            slivers: [
              SliverAppBar(
                floating: true,
                toolbarHeight: 48,
                titleSpacing: 16,
                centerTitle: false,
                title: searching
                    ? TextField(
                        autofocus: true,
                        onChanged: (v) => setState(() => query = v),
                        decoration: const InputDecoration(
                          hintText: 'Search inbox',
                          isDense: true,
                        ),
                      )
                    : Text('Inbox', style: type(23, FontWeight.w600)),
                actions: [
                  IconButton(
                    tooltip: 'Settings',
                    icon: const Icon(LucideIcons.settings2),
                    onPressed: () => go(
                      c,
                      SettingsPage(
                        prefs: widget.prefs,
                        session: widget.session,
                        onLogin: widget.onLogin,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: searching ? 'Close search' : 'Search inbox',
                    icon: Icon(
                      searching ? LucideIcons.x : LucideIcons.search,
                      size: 21,
                    ),
                    onPressed: () => setState(() {
                      searching = !searching;
                      query = '';
                    }),
                  ),
                  IconButton(
                    tooltip: 'People · New chat',
                    icon: const Icon(LucideIcons.usersRound),
                    onPressed: () => directory('New chat'),
                  ),
                  const SizedBox(width: 8),
                ],
              ),
              SliverAppBar(
                primary: false,
                pinned: true,
                toolbarHeight: 44,
                titleSpacing: 0,
                title: SizedBox(
                  height: 44,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    children: [
                      for (final f in [
                        'All',
                        'Chats',
                        'Channels',
                        'Agents',
                        'Archive',
                        'Low',
                      ])
                        Row(
                          children: [
                            if (f == 'Archive')
                              const SizedBox(
                                height: 18,
                                child: VerticalDivider(),
                              ),
                            InkWell(
                              borderRadius: BorderRadius.circular(24),
                              onTap: () {
                                widget.prefs.tick();
                                setState(() => filter = f);
                              },
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(minWidth: 44),
                                child: Center(
                                  child: AnimatedContainer(
                                    duration: motion(c),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 5,
                                    ),
                                    decoration: BoxDecoration(
                                      color: f == filter
                                          ? Theme.of(c).colorScheme.onSurface
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(24),
                                    ),
                                    child: Text(
                                      f,
                                      style: type(
                                        13,
                                        FontWeight.w600,
                                        f == filter
                                            ? Theme.of(c).colorScheme.surface
                                            : muted(c),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 2),
                          ],
                        ),
                    ],
                  ),
                ),
              ),
              if (filter == 'All' && query.isEmpty && pins.isNotEmpty)
                SliverToBoxAdapter(
                  child: Column(
                    children: [
                      const SizedBox(height: 12),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final r in pins.take(3))
                              Expanded(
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
                                            size: 80,
                                            active:
                                                read.contains(r.contact.id) ||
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
                                          margin: const EdgeInsets.symmetric(
                                            horizontal: 4,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 7,
                                            vertical: 4,
                                          ),
                                          decoration: BoxDecoration(
                                            color: plate(c),
                                            borderRadius: BorderRadius.circular(
                                              12,
                                            ),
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
                    ],
                  ),
                ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: const Divider(),
                ),
              ),
              if (visible.isEmpty)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      s.hasError
                          ? 'Could not load inbox.'
                          : s.hasData
                          ? (query.isEmpty
                                ? 'All caught up.'
                                : 'No matching conversations.')
                          : 'Loading inbox…',
                    ),
                  ),
                ),
              SliverList.separated(
                separatorBuilder: (_, _) =>
                    const Divider(indent: 80, height: .36, thickness: .36),
                itemCount: visible.length,
                itemBuilder: (c, i) {
                  final r = visible[i],
                      net = r.contact.routes
                          .firstWhere((e) => e.roomId == r.latest.roomId)
                          .network;
                  final unread = read.contains(r.contact.id) ? 0 : r.unread;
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
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Text(
                              DateUtils.isSameDay(r.latest.time, DateTime.now())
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
                                  r.latest.body,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(c).textTheme.bodyMedium!
                                      .copyWith(
                                        height: 1.35,
                                        color: unread > 0
                                            ? Theme.of(c).colorScheme.onSurface
                                            : muted(c),
                                        fontWeight: unread > 0
                                            ? FontWeight.w600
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
              const SliverToBoxAdapter(child: SizedBox(height: 8)),
            ],
          ),
        ),
      );
    },
  );
}

class DirectoryPage extends StatefulWidget {
  final Widget? settings;
  final String title;
  final PeopleBook people;
  final ValueChanged<Contact> onOpen;
  const DirectoryPage({
    super.key,
    required this.title,
    this.settings,
    required this.people,
    required this.onOpen,
  });
  @override
  State<DirectoryPage> createState() => _DirectoryPageState();
}

class _DirectoryPageState extends State<DirectoryPage> {
  String query = '';
  @override
  Widget build(BuildContext c) {
    final matches =
        widget.people.contacts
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
              icon: const Icon(LucideIcons.settings2),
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
                  prefixIcon: Icon(LucideIcons.search, size: 19),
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
                trailing: const Icon(LucideIcons.chevronRight, size: 16),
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
