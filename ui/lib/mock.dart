import 'dart:async';

import 'loom.dart';

String? _request;
LoomSession? _session;
Future<String> beeperRequestCode({required String email}) async =>
    _request = 'preview-${DateTime.now().microsecondsSinceEpoch}';
Future<LoomSession> beeperLogin({
  required String dataDir,
  required String request,
  required String code,
}) async {
  if (request != _request || code != '123456') {
    throw const FormatException('Use preview code 123456.');
  }
  _request = null;
  return _session = MockLoom();
}

Future<LoomSession?> restoreSession({required String dataDir}) async =>
    _session;

class MockLoom implements LoomSession, EventAnnotations {
  static const servers = {'!studio-discord:example.org': 'Field Notes'};
  // Shared media fixtures are distinct from device photos and unsent drafts.
  static const photos = {
    'coffee': 'Coffee at the counter',
    'camera': 'Contact sheet',
    'rocket': 'Evening launch',
    'chelsea': 'Studio visitor',
    'hubble_deep_field': 'Deep field',
    'brick': 'Brickwork study',
    'astronaut': 'From the space archive',
    'grass': 'Garden texture',
  };
  List<String> sharedPhotos(String personId) => switch (personId) {
    'ines' => photos.keys.toList(),
    'june' => ['camera', 'brick'],
    'studio' => ['rocket', 'hubble_deep_field'],
    _ => [],
  };
  final _reactions = <(String, String), String>{
    ('!ines-chat:example.org', 'ines-p4'): '❤️',
  };
  @override
  Future<void> react({
    required String roomId,
    required String itemId,
    required String key,
  }) async {
    final target = (roomId, itemId);
    if (_reactions[target] == key) {
      _reactions.remove(target);
    } else {
      _reactions[target] = key;
    }
    _updates.add(null);
  }

  @override
  DateTime? readTime(String room, String event) => _events.values
      .expand((v) => v)
      .where((e) => e.roomId == room && e.id == event)
      .firstOrNull
      ?.readAt;
  final _updates = StreamController<void>.broadcast(sync: true);
  final _people = <Contact>[];
  final _events = <String, List<Event>>{};
  final _unread = <String, int>{};
  int _sequence = 0;
  final _pins = {'ines', 'milo', 'theo', 'june', 'studio', 'sage'};
  late final DateTime day;

  MockLoom({DateTime? now}) {
    final base = now ?? DateTime.now();
    day = DateTime(base.year, base.month, base.day);
    void add(
      String id,
      String name,
      List<Network> nets,
      String last,
      int mins,
      int unread, [
      Kind kind = Kind.chats,
    ]) {
      final routes = nets
          .map(
            (n) => (
              roomId: '!$id-${n.name}:example.org',
              network: n,
              handle: switch (n) {
                Network.matrix => '@$id:example.org',
                Network.chat => '$id@example.org',
                Network.discord => '@$id.studio',
              },
            ),
          )
          .toList();
      _people.add((id: id, name: name, routes: routes, kind: kind));
      _unread[id] = unread;
      _events[id] = [
        (
          id: '$id-0',
          roomId: routes.first.roomId,
          body: last,
          time: day.add(Duration(minutes: mins)),
          delivery: Delivery.received,
          readAt: null,
          reactions: const <String, int>{},
        ),
      ];
    }

    add(
      'ines',
      'Inés Park',
      [Network.chat, Network.discord],
      'See you by the west doors.',
      582,
      3,
    );
    add('milo', 'Milo Reyes', [Network.discord], 'Found it!', 573, 1);
    add('theo', 'Theo Ellis', [Network.matrix], 'Recorder’s ready.', 555, 0);
    add(
      'studio',
      'Studio radio',
      [Network.discord],
      'June: Putting this one on repeat. The live version sounds so different.',
      548,
      6,
      Kind.channels,
    );
    add(
      'june',
      'June Ito',
      [Network.chat],
      'Can you send the contact sheet? I’d love to see how the last roll turned out.',
      550,
      2,
    );
    add(
      'sage',
      'Sage Walker',
      [Network.matrix, Network.chat],
      'There’s a print fair on Sunday.',
      510,
      0,
    );
    add(
      'dispatch',
      'Dispatch',
      [Network.matrix],
      'Your morning digest is ready.',
      461,
      0,
      Kind.agents,
    );
    add(
      'rowan',
      'Rowan Chen',
      [Network.chat],
      'Thank you for the scans.',
      -650,
      0,
    );
    add(
      'alex',
      'Alex Bell',
      [Network.discord],
      'Let’s pick this up next week.',
      -1040,
      0,
    );
    final routes = _people.first.routes;
    add(
      'lev',
      'Lev Novak',
      [Network.discord],
      'Here’s the track I meant.',
      449,
      1,
    );
    add('remy', 'Remy Diaz', [Network.chat], 'We saved you a seat.', 430, 0);
    add(
      'nora',
      'Nora James',
      [Network.chat],
      'I can drop the prints off tomorrow.',
      -552,
      0,
    );
    add('ash', 'Ash Chen', [Network.discord], 'Tuesday works for me.', -648, 0);
    add(
      'ruth',
      'Ruth Finn',
      [Network.chat],
      'Just sent the invitation.',
      -702,
      0,
    );
    final prior = [
      (0, 535, false, 'Did you see the listening room is open again?'),
      (0, 536, false, 'They kept the old speakers.'),
      (0, 538, true, 'The ones from the archive? I thought those were gone.'),
      (0, 540, false, 'They had them in storage while they fixed the roof.'),
      (0, 541, false, 'First record on the list is Blue Train.'),
      (0, 544, true, 'That settles it. What time do the doors open?'),
      (1, 567, false, 'Ten. I saved us a spot for the first session.'),
      (1, 570, true, 'Perfect. I’ll get there a little early.'),
      (1, 571, true, 'I can grab coffee on the way.'),
    ];
    _events['ines']!.insertAll(
      0,
      prior.indexed.map(
        (v) => (
          id: 'ines-p${v.$1}',
          roomId: routes[v.$2.$1].roomId,
          time: day.add(Duration(minutes: v.$2.$2)),
          body: v.$2.$4,
          delivery: v.$2.$3 ? Delivery.read : Delivery.received,
          readAt: v.$2.$3 ? day.add(Duration(minutes: v.$2.$2 + 1)) : null,
          reactions: const <String, int>{},
        ),
      ),
    );
  }
  Stream<T> _watch<T>(T Function() snapshot) => Stream.multi((sink) {
    final sub = _updates.stream.listen((_) {
      sink.add(snapshot());
    });
    sink.onCancel = sub.cancel;
    sink.add(snapshot());
  });
  PeopleBook get book =>
      PeopleBook(_people, _pins, {'alex': Folder.archive, 'rowan': Folder.low});
  @override
  String userId() => '@avery:example.org';
  @override
  Stream<String> startSync() async* {
    yield 'running';
  }

  @override
  Stream<List<RoomSummary>> rooms() => _watch(() {
    final rows = <RoomSummary>[];
    for (final p in _people) {
      for (final r in p.routes) {
        final e = _events[p.id]!.where((e) => e.roomId == r.roomId).lastOrNull;
        rows.add(
          RoomSummary(
            id: r.roomId,
            name: p.name,
            encrypted: true,
            unread: BigInt.from(r == p.routes.first ? _unread[p.id]! : 0),
            lastSender: e == null
                ? null
                : e.delivery == Delivery.received
                ? r.handle
                : userId(),
            lastMessage: e?.body,
            lastTs: e == null
                ? null
                : BigInt.from(e.time.millisecondsSinceEpoch),
          ),
        );
      }
    }
    return rows..sort(
      (a, b) => (b.lastTs ?? BigInt.zero).compareTo(a.lastTs ?? BigInt.zero),
    );
  });
  @override
  Stream<List<TimelineEntry>> timeline({required String roomId}) => _watch(
    () => _events.values
        .expand((v) => v)
        .where((e) => e.roomId == roomId)
        .map(
          (e) => TimelineEntry(
            edited: false,
            readBy: e.readAt == null ? [] : ['@reader:example.org'],
            reactions: {?_reactions[(roomId, e.id)]: 1},
            id: e.id,
            sender: e.delivery == Delivery.received
                ? '@${e.id.split('-').first}:example.org'
                : userId(),
            body: e.body,
            ts: BigInt.from(e.time.millisecondsSinceEpoch),
            isOwn: e.delivery != Delivery.received,
            kind: 'text',
            sendState: e.delivery != Delivery.received ? 'sent' : null,
          ),
        )
        .toList(),
  );
  @override
  Future<bool> paginateBack({
    required String roomId,
    required int count,
  }) async => true;
  @override
  Future<void> recover({required String recoveryKey}) async =>
      throw UnsupportedError('Recovery is unavailable in preview.');
  @override
  Future<E2eeStatus> e2EeStatus() async => const E2eeStatus(
    deviceId: 'PREVIEW',
    recovery: 'unknown',
    backup: 'unknown',
    crossSigningComplete: false,
    deviceVerified: false,
  );
  @override
  Future<void> sendText({required String roomId, required String body}) async {
    final p = _people.singleWhere(
      (p) => p.routes.any((e) => e.roomId == roomId),
    );
    if (body.trim().isEmpty) return;
    final transactionId = 'preview-${_sequence++}';
    // Fixtures run on a 09:42 demo clock, so new messages always follow the seed.
    final last = _events.values
        .map((v) => v.last.time)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    _events[p.id]!.add((
      id: transactionId,
      roomId: roomId,
      time: last.add(const Duration(minutes: 1)),
      body: body.trim(),
      delivery: Delivery.sent,
      readAt: null,
      reactions: const <String, int>{},
    ));
    _updates.add(null);
  }
}
