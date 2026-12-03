import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'src/rust/api/loom.dart';
import 'src/rust/frb_generated.dart';

/// Spike safety rail: the composer only appears in rooms whose name starts
/// with this, so the spike can never message a real chat.
const testRoomPrefix = 'Loom spike';

late String dataDir;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  dataDir = '${(await getApplicationSupportDirectory()).path}/loom';
  runApp(const LoomApp());
}

class LoomApp extends StatelessWidget {
  const LoomApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Loom spike',
        theme: ThemeData(colorSchemeSeed: const Color(0xFF6B4EFF), useMaterial3: true),
        home: const Boot(),
      );
}

class Boot extends StatefulWidget {
  const Boot({super.key});
  @override
  State<Boot> createState() => _BootState();
}

class _BootState extends State<Boot> {
  @override
  void initState() {
    super.initState();
    restoreSession(dataDir: dataDir).then((s) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(MaterialPageRoute(
          builder: (_) => s == null ? const LoginPage() : RoomsPage(session: s)));
    }, onError: (e) {
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => LoginPage(error: '$e')));
    });
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CircularProgressIndicator()));
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.error});
  final String? error;
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final email = TextEditingController();
  final code = TextEditingController();
  String? request;
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    error = widget.error;
  }

  Future<void> run(Future<void> Function() f) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await f();
    } catch (e) {
      setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Sign in with Beeper')),
      body: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            key: const Key('email'),
            controller: email,
            enabled: request == null,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
          if (request != null)
            TextField(
              key: const Key('code'),
              controller: code,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Code from email'),
            ),
          const SizedBox(height: 16),
          FilledButton(
            key: const Key('submit'),
            onPressed: busy
                ? null
                : () => run(() async {
                      if (request == null) {
                        final r = await beeperRequestCode(email: email.text.trim());
                        setState(() => request = r);
                      } else {
                        final s = await beeperLogin(
                            dataDir: dataDir, request: request!, code: code.text.trim(), deviceName: 'Loom spike');
                        if (!context.mounted) return;
                        Navigator.of(context).pushReplacement(
                            MaterialPageRoute(builder: (_) => RoomsPage(session: s)));
                      }
                    }),
            child: Text(request == null ? 'Email me a code' : 'Sign in'),
          ),
          if (busy) const Padding(padding: EdgeInsets.all(16), child: LinearProgressIndicator()),
          if (error != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
        ]),
      ),
    );
  }
}

String _time(int? ms) {
  if (ms == null) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
  return '${t.month}/${t.day}';
}

class RoomsPage extends StatefulWidget {
  const RoomsPage({super.key, required this.session});
  final LoomSession session;
  @override
  State<RoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<RoomsPage> {
  String syncState = 'starting';
  List<RoomSummary>? rooms;
  E2eeStatus? e2ee;
  final subs = <StreamSubscription>[];
  final opened = DateTime.now();
  Duration? firstList;

  @override
  void initState() {
    super.initState();
    subs.add(widget.session.startSync().listen((s) {
      setState(() => syncState = s);
      if (s == 'running' && rooms == null) {
        subs.add(widget.session.rooms().listen((r) => setState(() {
              rooms = r;
              if (r.isNotEmpty) firstList ??= DateTime.now().difference(opened);
            })));
      }
    }));
    refreshE2ee();
  }

  Future<void> refreshE2ee() async {
    try {
      final s = await widget.session.e2EeStatus();
      if (mounted) setState(() => e2ee = s);
    } catch (_) {}
  }

  @override
  void dispose() {
    for (final s in subs) {
      s.cancel();
    }
    super.dispose();
  }

  Future<void> recoverDialog() async {
    final ctl = TextEditingController();
    final key = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Recovery key'),
        content: TextField(key: const Key('recovery'), controller: ctl, maxLines: 3),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
          FilledButton(
              key: const Key('recover'),
              onPressed: () => Navigator.pop(c, ctl.text),
              child: const Text('Unlock')),
        ],
      ),
    );
    if (key == null || key.trim().isEmpty) return;
    try {
      await widget.session.recover(recoveryKey: key);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
      }
    }
    await refreshE2ee();
  }

  @override
  Widget build(BuildContext context) {
    final r = rooms;
    final s = e2ee;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Loom'),
        actions: [
          IconButton(
              key: const Key('keys'),
              tooltip: 'Recovery key',
              icon: Icon(s?.recovery == 'Enabled' ? Icons.verified_user : Icons.key),
              onPressed: recoverDialog),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(20),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '${widget.session.userId()} · sync: $syncState'
              '${firstList != null ? ' · list in ${firstList!.inMilliseconds} ms' : ''}'
              '${s != null ? ' · ${s.deviceId} recovery ${s.recovery}' : ''}',
              style: Theme.of(context).textTheme.labelSmall,
            ),
          ),
        ),
      ),
      body: r == null
          ? const Center(child: CircularProgressIndicator())
          : ListView.separated(
              itemCount: r.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (c, i) {
                final room = r[i];
                final preview = room.lastMessage == null
                    ? ''
                    : '${room.lastSender != null ? '${room.lastSender}: ' : ''}${room.lastMessage}';
                return ListTile(
                  leading: CircleAvatar(
                      child: Text(room.name.isEmpty ? '?' : room.name.characters.first)),
                  title: Row(children: [
                    if (room.encrypted) const Icon(Icons.lock, size: 14),
                    if (room.encrypted) const SizedBox(width: 4),
                    Expanded(child: Text(room.name, overflow: TextOverflow.ellipsis)),
                    Text(_time(room.lastTs?.toInt()), style: Theme.of(context).textTheme.labelSmall),
                  ]),
                  subtitle: Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: room.unread > BigInt.zero
                      ? Badge(label: Text('${room.unread}'))
                      : null,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => RoomPage(session: widget.session, room: room))),
                );
              },
            ),
    );
  }
}

class RoomPage extends StatefulWidget {
  const RoomPage({super.key, required this.session, required this.room});
  final LoomSession session;
  final RoomSummary room;
  @override
  State<RoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<RoomPage> {
  List<TimelineEntry> items = [];
  StreamSubscription? sub;
  final composer = TextEditingController();
  bool get canSend => widget.room.name.startsWith(testRoomPrefix);

  @override
  void initState() {
    super.initState();
    sub = widget.session
        .timeline(roomId: widget.room.id)
        .listen((i) => setState(() => items = i));
    widget.session.paginateBack(roomId: widget.room.id, count: 40);
  }

  @override
  void dispose() {
    sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = items.reversed.toList();
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.room.name)),
      body: Column(children: [
        Expanded(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.all(8),
            itemCount: shown.length,
            itemBuilder: (c, i) {
              final e = shown[i];
              if (e.kind == 'state') {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Center(
                      child: Text(e.body,
                          style: Theme.of(context).textTheme.labelSmall,
                          textAlign: TextAlign.center)),
                );
              }
              return Align(
                alignment: e.isOwn ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.symmetric(vertical: 3),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  constraints: const BoxConstraints(maxWidth: 300),
                  decoration: BoxDecoration(
                    color: e.kind == 'utd'
                        ? scheme.errorContainer
                        : e.isOwn
                            ? scheme.primaryContainer
                            : scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (!e.isOwn)
                      Text(e.senderName ?? e.sender,
                          style: Theme.of(context).textTheme.labelSmall),
                    Text(e.body),
                    Text(
                      '${_time(e.ts.toInt())}${e.sendState != null ? ' · ${e.sendState}' : ''}',
                      style: Theme.of(context).textTheme.labelSmall,
                    ),
                  ]),
                ),
              );
            },
          ),
        ),
        if (canSend)
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    key: const Key('composer'),
                    controller: composer,
                    decoration: const InputDecoration(
                        hintText: 'Message', border: OutlineInputBorder()),
                  ),
                ),
                IconButton(
                  key: const Key('send'),
                  icon: const Icon(Icons.send),
                  onPressed: () {
                    final t = composer.text.trim();
                    if (t.isEmpty) return;
                    composer.clear();
                    widget.session.sendText(roomId: widget.room.id, body: t);
                  },
                ),
              ]),
            ),
          )
        else
          const SafeArea(
              child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('Read-only in the spike (not a test room)'))),
      ]),
    );
  }
}
