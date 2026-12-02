import 'dart:async';

import 'package:flutter/services.dart';

import 'style.dart';
import 'mock.dart';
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
  late LoomSession session = demo;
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
      home: Inbox(
        key: ObjectKey(session),
        session: session,
        people: demo.book,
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
  bool searching = false;
  final read = <String>{}; // Local to the fixture session; no receipt is sent.
  void open(Contact p, {String? room}) {
    setState(() => read.add(p.id));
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
      final pins = visible.where((r) => r.pinned).toList();
      void pick(ThreadRow r) {
        open(r.contact, room: r.latest.roomId);
      }

      return Scaffold(
        floatingActionButton: FloatingActionButton.extended(
          backgroundColor: blue,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          onPressed: () => directory('New chat'),
          label: const Text('New chat'),
          icon: const Icon(LucideIcons.squarePen, size: 19),
        ),
        body: CustomScrollView(
          slivers: [
            SliverAppBar(
              floating: true,
              title: const Brand(),
              actions: [
                IconButton(
                  tooltip: 'People',
                  icon: const Icon(LucideIcons.usersRound),
                  onPressed: () => directory('People'),
                ),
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
                const SizedBox(width: 8),
              ],
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 12, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: searching
                          ? TextField(
                              autofocus: true,
                              onChanged: (v) => setState(() => query = v),
                              decoration: const InputDecoration(
                                hintText: 'Search inbox',
                              ),
                            )
                          : Text('Inbox', style: type(40, FontWeight.w500)),
                    ),
                    IconButton(
                      tooltip: searching ? 'Close search' : 'Search inbox',
                      icon: Icon(
                        searching ? LucideIcons.x : LucideIcons.search,
                      ),
                      onPressed: () => setState(() {
                        searching = !searching;
                        query = '';
                      }),
                    ),
                  ],
                ),
              ),
            ),
            SliverAppBar(
              primary: false,
              pinned: true,
              toolbarHeight: 52,
              titleSpacing: 0,
              title: SizedBox(
                height: 48,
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
                            child: Center(
                              child: AnimatedContainer(
                                duration: motion(c),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 15,
                                  vertical: 7,
                                ),
                                decoration: BoxDecoration(
                                  color: f == filter
                                      ? Theme.of(c).colorScheme.onSurface
                                      : plate(c),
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
                          const SizedBox(width: 6),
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
                    const Section('Pinned'),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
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
                                      Avatar(r.contact, size: 60),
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
                                            8,
                                          ),
                                        ),
                                        child: Text(
                                          r.latest.body,
                                          maxLines: 1,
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
              child: Section(
                filter == 'All' ? 'Recent conversations' : filter,
                detail: '${visible.length}',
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
            SliverList.builder(
              itemCount: visible.length,
              itemBuilder: (c, i) {
                final r = visible[i],
                    net = r.contact.routes
                        .firstWhere((e) => e.roomId == r.latest.roomId)
                        .network;
                final unread = read.contains(r.contact.id) ? 0 : r.unread;
                return InkWell(
                  key: ValueKey(r.contact.id),
                  onTap: () => pick(r),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: [
                        Avatar(r.contact),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  color: Theme.of(c).dividerTheme.color!,
                                  width: .6,
                                ),
                              ),
                            ),
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        r.contact.name,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: type(
                                          17,
                                          unread > 0
                                              ? FontWeight.w600
                                              : FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      DateUtils.isSameDay(
                                            r.latest.time,
                                            DateTime.now(),
                                          )
                                          ? clock(r.latest.time)
                                          : 'Yesterday',
                                      style: type(
                                        12,
                                        FontWeight.w400,
                                        muted(c),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 5),
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        r.latest.body,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: type(
                                          14,
                                          FontWeight.w400,
                                          muted(c),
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
                                          borderRadius: BorderRadius.circular(
                                            20,
                                          ),
                                        ),
                                        child: Text(
                                          '$unread',
                                          style: type(
                                            12,
                                            FontWeight.w600,
                                            ink(net),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
            const SliverToBoxAdapter(child: SizedBox(height: 100)),
          ],
        ),
      );
    },
  );
}

class DirectoryPage extends StatefulWidget {
  final String title;
  final PeopleBook people;
  final ValueChanged<Contact> onOpen;
  const DirectoryPage({
    super.key,
    required this.title,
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
      appBar: AppBar(),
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
