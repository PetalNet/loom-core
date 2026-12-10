import "dart:async";
import "dart:typed_data";

import "package:flutter/services.dart" show rootBundle;
import "package:http/http.dart" as http;

import "../../../../loom.dart";

String? _request;
LoomSession? _session;
Future<String> beeperRequestCode({required String email}) async =>
    _request = "preview-${DateTime.now().microsecondsSinceEpoch}";
Future<LoomSession> beeperLogin({
  required String dataDir,
  required String request,
  required String code,
}) async {
  if (request != _request || code != "123456") {
    throw const FormatException("Use preview code 123456.");
  }
  _request = null;
  return _session = MockLoom(typingDemo: true);
}

Future<LoomSession?> restoreSession({required String dataDir}) async =>
    _session;

class MockLoom implements LoomSession, EventAnnotations {
  new({DateTime? now, this.typingDemo = false}) {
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
              roomId: "!$id-${n.name}:example.org",
              network: n,
              handle: switch (n) {
                Network.matrix => "@$id:example.org",
                Network.chat => "$id@example.org",
                Network.discord => "@$id.studio",
                _ => id,
              },
            ),
          )
          .toList();
      _people.add((id: id, name: name, routes: routes, kind: kind));
      _unread[id] = unread;
      _events[id] = [
        (
          id: "$id-0",
          roomId: routes.first.roomId,
          body: last,
          time: day.add(Duration(minutes: mins)),
          delivery: Delivery.received,
          readAt: null,
          reactions: const <String, List<String>>{},
          media: null,
          reply: null,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
          tapbacks: const <String, Tapback>{},
          eventId: null,
          geo: null,
          html: null,
          sender: null,
          senderName: null,
          senderAvatar: null,
          kind: "text",
          edited: false,
        ),
      ];
    }

    add(
      "ines",
      "Inés Park",
      [Network.chat, Network.discord],
      "See you by the west doors.",
      582,
      3,
    );
    add("milo", "Milo Reyes", [Network.discord], "Found it!", 573, 1);
    add("theo", "Theo Ellis", [Network.matrix], "Recorder’s ready.", 555, 0);
    add(
      "iris",
      "Iris Hall",
      [Network.discord],
      "The new sleeve looks beautiful.",
      548,
      1,
    );
    add(
      "studio",
      "Studio radio",
      [Network.discord],
      "June: Putting this one on repeat. The live version sounds so different.",
      548,
      6,
      Kind.channels,
    );
    add(
      "june",
      "June Ito",
      [Network.chat],
      "Can you send the contact sheet? I’d love to see how the last roll turned out.",
      550,
      2,
    );
    add(
      "sage",
      "Sage Walker",
      [Network.matrix, Network.chat],
      "There’s a print fair on Sunday.",
      510,
      0,
    );
    add(
      "dispatch",
      "Dispatch",
      [Network.matrix],
      "Your morning digest is ready.",
      461,
      0,
      Kind.agents,
    );
    add(
      "darkroom",
      "Darkroom",
      [Network.discord],
      "Remy: The new test strips are on the drying rack.",
      515,
      2,
      Kind.channels,
    );
    add(
      "weekenders",
      "Weekend walks",
      [Network.matrix],
      "Theo: Meet at the west gate at ten?",
      478,
      0,
      Kind.channels,
    );
    add(
      "printroom",
      "Print room",
      [Network.chat],
      "Nora: I booked the risograph for Friday.",
      -392,
      0,
      Kind.channels,
    );
    add(
      "marquee",
      "Marquee",
      [Network.discord],
      "Two seats opened up for the late screening.",
      449,
      1,
      Kind.agents,
    );
    add(
      "courier",
      "Parcel tracker",
      [Network.matrix],
      "Your film mailer arrived at the lab.",
      -482,
      0,
      Kind.agents,
    );
    for (final (id, name, net, body, minute) in const [
      (
        "gear",
        "Gear swap",
        Network.discord,
        "Ash: Does anyone need a spare light meter?",
        485,
      ),
      (
        "screenings",
        "Screenings",
        Network.chat,
        "Lev: The archive print is here.",
        461,
      ),
      (
        "listening",
        "Listening room",
        Network.matrix,
        "Milo: Side B starts in five minutes.",
        454,
      ),
      (
        "edits",
        "Edit suite",
        Network.discord,
        "June: Version three is up for review.",
        420,
      ),
      (
        "crew",
        "Studio crew",
        Network.chat,
        "Nora: Sunday’s rota is on the board.",
        -360,
      ),
    ]) {
      add(id, name, [net], body, minute, 0, Kind.channels);
    }
    for (final (id, name, net, body, minute) in const [
      (
        "weather",
        "Weather",
        Network.matrix,
        "Clear skies for the walk to the studio.",
        512,
      ),
      (
        "calendar",
        "Daybook",
        Network.chat,
        "Listening session at ten today.",
        503,
      ),
      (
        "relay",
        "Relay",
        Network.discord,
        "All three bridges are connected.",
        421,
      ),
      (
        "library",
        "Library",
        Network.matrix,
        "Your reserved catalogue is ready.",
        410,
      ),
      (
        "metronome",
        "Metronome",
        Network.discord,
        "Last rehearsal: 92 BPM.",
        399,
      ),
      (
        "proofs",
        "Proof reader",
        Network.chat,
        "The contact sheets finished exporting.",
        -240,
      ),
    ]) {
      add(id, name, [net], body, minute, 0, Kind.agents);
    }
    add(
      "rowan",
      "Rowan Chen",
      [Network.chat],
      "Thank you for the scans.",
      -650,
      0,
    );
    add(
      "alex",
      "Alex Bell",
      [Network.discord],
      "Let’s pick this up next week.",
      -1040,
      0,
    );
    final routes = _people.first.routes;
    add(
      "lev",
      "Lev Novak",
      [Network.discord],
      "Here’s the track I meant.",
      449,
      1,
    );
    add("remy", "Remy Diaz", [Network.chat], "We saved you a seat.", 430, 0);
    add(
      "nora",
      "Nora James",
      [Network.chat],
      "I can drop the prints off tomorrow.",
      -552,
      0,
    );
    add("ash", "Ash Chen", [Network.discord], "Tuesday works for me.", -648, 0);
    add(
      "ruth",
      "Ruth Finn",
      [Network.chat],
      "Just sent the invitation.",
      -702,
      0,
    );
    // Two photos in June's chat, so the offline preview shows the
    // lightbox's count, strip and page dots.
    _events["june"]!.insertAll(0, [
      for (final (i, (photo, mins)) in [
        ("camera", 540),
        ("brick", 545),
      ].indexed)
        (
          id: "june-photo$i",
          roomId: _people.firstWhere((p) => p.id == "june").routes.first.roomId,
          time: day.add(Duration(minutes: mins)),
          body: photos[photo]!,
          delivery: Delivery.received,
          readAt: null,
          reactions: const <String, List<String>>{},
          media: MediaInfo(
            source: photo,
            filename: "$photo.jpg",
            mimetype: "image/jpeg",
            width: 512,
            height: 512,
            size: BigInt.from(photo == "camera" ? 45416 : 31605),
          ),
          reply: null,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
          tapbacks: const <String, Tapback>{},
          eventId: null,
          geo: null,
          html: null,
          sender: null,
          senderName: null,
          senderAvatar: null,
          kind: "text",
          edited: false,
        ),
    ]);
    // A video, so the preview demos playback in the lightbox (lightbox2).
    _events["june"]!.insert(2, (
      id: "june-video",
      roomId: _people.firstWhere((p) => p.id == "june").routes.first.roomId,
      time: day.add(const Duration(minutes: 547)),
      body: "Launch reel",
      delivery: Delivery.received,
      readAt: null,
      reactions: const <String, List<String>>{},
      media: MediaInfo(
        source: "launch.webm",
        thumbnail: "launch",
        filename: "launch.webm",
        mimetype: "video/webm",
        width: 640,
        height: 360,
        size: BigInt.from(582843),
        durationMs: BigInt.from(6000),
      ),
      reply: null,
      readers: const <ReadReceipt>[],
      rejected: null,
      myReactions: const <String, String>{},
      tapbacks: const <String, Tapback>{},
      eventId: null,
      geo: null,
      html: null,
      sender: null,
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
    ));
    // A shared article, so the preview demos the link card (#172).
    _events["june"]!.insert(_events["june"]!.length - 1, (
      id: "june-link",
      roomId: _people.firstWhere((p) => p.id == "june").routes.first.roomId,
      time: day.add(const Duration(minutes: 549)),
      body: "https://www.androidauthority.com/google-messages-web-new-ui-rcs-group-controls-3742511/?utm_source=share&utm_medium=social&fbclid=IwAR0x",
      delivery: Delivery.received,
      readAt: null,
      reactions: const <String, List<String>>{},
      media: null,
      reply: null,
      readers: const <ReadReceipt>[],
      rejected: null,
      myReactions: const <String, String>{},
      tapbacks: const <String, Tapback>{},
      eventId: null,
      geo: null,
      html: null,
      sender: null,
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
    ));
    final prior = [
      (0, 535, false, "Did you see the listening room is open again?"),
      (0, 536, false, "They kept the old speakers."),
      (0, 538, true, "The ones from the archive? I thought those were gone."),
      (0, 540, false, "They had them in storage while they fixed the roof."),
      (0, 541, false, "First record on the list is Blue Train."),
      (0, 544, true, "That settles it. What time do the doors open?"),
      (1, 567, false, "Ten. I saved us a spot for the first session."),
      (1, 570, true, "Perfect. I’ll get there a little early."),
      (1, 571, true, "I can grab coffee on the way."),
    ];
    _events["ines"]!.insertAll(
      0,
      prior.indexed.map(
        (v) => (
          id: "ines-p${v.$1}",
          roomId: routes[v.$2.$1].roomId,
          time: day.add(Duration(minutes: v.$2.$2)),
          body: v.$2.$4,
          delivery: v.$2.$3 ? Delivery.read : Delivery.received,
          readAt: v.$2.$3 ? day.add(Duration(minutes: v.$2.$2 + 1)) : null,
          reactions: const <String, List<String>>{},
          media: null,
          reply: null,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
          tapbacks: const <String, Tapback>{},
          eventId: null,
          geo: null,
          html: null,
          sender: null,
          senderName: null,
          senderAvatar: null,
          kind: "text",
          edited: false,
        ),
      ),
    );
    // A group run, so the preview shows names and faces (stock2, 5-7).
    final walk = _people.firstWhere((p) => p.id == "weekenders").routes.first;
    _events["weekenders"]!.insertAll(0, [
      for (final (n, (who, name, face, mins, body, quote)) in [
        (
          "theo",
          "Theo Ellis",
          "grass",
          462,
          "Anyone up for the river path?",
          null,
        ),
        (
          "theo",
          "Theo Ellis",
          "grass",
          463,
          "It should be dry by Saturday.",
          null,
        ),
        // A reply to the message right above it, as bridges send them.
        (
          "remy",
          "Remy Diaz",
          null,
          464,
          "Same. I’ll bring the thermos.",
          const ReplyQuote(
            eventId: "walk-1",
            sender: "@theo:example.org",
            senderName: "Theo Ellis",
            body: "It should be dry by Saturday.",
          ),
        ),
        (null, null, null, 466, "I’m in.", null),
      ].indexed)
        (
          id: "walk-$n",
          roomId: walk.roomId,
          time: day.add(Duration(minutes: mins)),
          body: body,
          delivery: who == null ? Delivery.read : Delivery.received,
          readAt: null,
          reactions: const <String, List<String>>{},
          media: null,
          reply: quote,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
          tapbacks: const <String, Tapback>{},
          eventId: null,
          geo: null,
          html: null,
          sender: who == null ? null : "@$who:example.org",
          senderName: name,
          senderAvatar: face,
          kind: "text",
          edited: false,
        ),
    ]);
    final last = _events["weekenders"]!.removeLast();
    _events["weekenders"]!.add((
      id: last.id,
      roomId: last.roomId,
      time: last.time,
      body: "Meet at the west gate at ten?",
      delivery: last.delivery,
      readAt: null,
      reactions: const <String, List<String>>{},
      media: null,
      reply: null,
      readers: const <ReadReceipt>[],
      rejected: null,
      myReactions: const <String, String>{},
      tapbacks: const <String, Tapback>{},
      eventId: null,
      geo: null,
      html: null,
      sender: "@theo:example.org",
      senderName: "Theo Ellis",
      senderAvatar: "grass",
      kind: "text",
      edited: false,
    ));
    // A received location, so the preview shows the incoming card too.
    _events["ines"]!.insert(7, (
      id: "ines-geo",
      roomId: routes[1].roomId,
      time: day.add(const Duration(minutes: 568)),
      body: "Location: 38.64880, -90.31080",
      delivery: Delivery.received,
      readAt: null,
      reactions: const <String, List<String>>{},
      media: null,
      reply: null,
      readers: const <ReadReceipt>[],
      rejected: null,
      myReactions: const <String, String>{},
      tapbacks: const <String, Tapback>{},
      eventId: null,
      geo: "geo:38.6488,-90.3108;u=20",
      html: null,
      sender: null,
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
    ));
  }

  /// The preview shows Inés typing; tests leave it off so frames settle.
  final bool typingDemo;

  static const servers = {
    "!studio-discord:example.org": "Field Notes",
    "!darkroom-discord:example.org": "Field Notes",
    "!gear-discord:example.org": "Field Notes",
    "!edits-discord:example.org": "Cutting Room",
  };
  // Shared media fixtures are distinct from device photos and unsent drafts.
  static const photos = {
    "coffee": "Coffee at the counter",
    "camera": "Contact sheet",
    "rocket": "Evening launch",
    "chelsea": "Studio visitor",
    "hubble_deep_field": "Deep field",
    "brick": "Brickwork study",
    "astronaut": "From the space archive",
    "grass": "Garden texture",
  };
  List<String> sharedPhotos(String personId) => switch (personId) {
    "ines" => photos.keys.toList(),
    "june" => ["camera", "brick"],
    "studio" => ["rocket", "hubble_deep_field"],
    _ => [],
  };
  final _reactions = <(String, String), String>{
    ("!ines-chat:example.org", "ines-p4"): "❤️",
  };

  static const _me = "@avery:example.org";
  static const _ines = "@ines:example.org";
  static const _theo = "@theo:example.org";

  /// Tapback #5 in each state for the preview: everyone's counts, and
  /// this account's tapbacks with their receipt step.
  static const _tapbackDemo =
      <String, (Map<String, List<String>>, Map<String, Tapback>)>{
        "ines-p0": (
          {
            "❤️": [_ines],
          },
          {},
        ),
        "ines-p1": (
          {
            "👍": [_me],
            "😂": [_ines, _theo],
          },
          {"👍": Tapback(step: "seen", retry: false)},
        ),
        "ines-p2": (
          {
            "‼️": [_me],
          },
          {"‼️": Tapback(step: "sending", retry: false)},
        ),
        "ines-p3": (
          {
            "❓": [_me],
          },
          {"❓": Tapback(step: "delivered", retry: false)},
        ),
        "ines-p5": (
          {
            "👎": [_me],
          },
          {"👎": Tapback(step: "failed", retry: false)},
        ),
        "ines-p6": (
          {
            "❤️": [_ines],
            "👍": [_me],
          },
          {"👍": Tapback(step: "sent", retry: false)},
        ),
        "ines-p8": (
          {
            "❤️": [_me],
          },
          {"❤️": Tapback(step: "sent", reason: "Bridge busy", retry: true)},
        ),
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
  final _pins = {
    "ines",
    "milo",
    "theo",
    "june",
    "iris",
    "sage",
    "studio",
    "darkroom",
    "weekenders",
    "printroom",
    "gear",
    "screenings",
    "dispatch",
    "marquee",
    "courier",
    "weather",
    "calendar",
    "relay",
  };
  late final DateTime day;
  Stream<T> _watch<T>(T Function() snapshot) => Stream.multi((sink) {
    final sub = _updates.stream.listen((_) {
      sink.add(snapshot());
    });
    sink
      ..onCancel = sub.cancel
      ..add(snapshot());
  });
  final _folders = <String, Folder>{
    "alex": Folder.archive,
    "rowan": Folder.low,
  };
  final _muted = <String>{};
  PeopleBook get book => PeopleBook(_people, _pins, _folders);
  String _person(String roomId) =>
      _people.firstWhere((p) => p.routes.any((r) => r.roomId == roomId)).id;
  @override
  Future<void> setFavourite({required String roomId, required bool on}) async {
    final id = _person(roomId);
    on ? _pins.add(id) : _pins.remove(id);
    _updates.add(null);
  }

  @override
  Future<void> setLowPriority({
    required String roomId,
    required bool on,
  }) async {
    final id = _person(roomId);
    on ? _folders[id] = Folder.low : _folders.remove(id);
    _updates.add(null);
  }

  String _links = "{}";
  @override
  Future<String> peopleLinks() async => _links;
  @override
  Future<void> setPeopleLinks(String json) async => _links = json;

  @override
  Future<void> setArchived({required String roomId, required bool on}) async {
    final id = _person(roomId);
    on ? _folders[id] = Folder.archive : _folders.remove(id);
    _updates.add(null);
  }

  /// The chat's person, then whoever else has written in it.
  @override
  Future<List<Typer>> mentionCandidates({required String roomId}) async {
    final contact = _people.firstWhere(
      (p) => p.routes.any((r) => r.roomId == roomId),
    );
    final people = <String, Typer>{
      "@${contact.id}:example.org": Typer(
        userId: "@${contact.id}:example.org",
        name: contact.name,
      ),
    };
    for (final e in _events[contact.id] ?? const <Event>[]) {
      if (e.sender case final id? when e.delivery == Delivery.received) {
        people.putIfAbsent(
          id,
          () => Typer(userId: id, name: e.senderName ?? id),
        );
      }
    }
    return people.values.toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  /// The preview's typing demo: Inés in her DM, Theo and Remy (who has no
  /// photo) in Weekend walks.
  @override
  Stream<List<Typer>> typing({required String roomId}) => Stream.value(
    !typingDemo || !_isFirstRoute(roomId)
        ? const <Typer>[]
        : switch (_person(roomId)) {
            "ines" => const [Typer(userId: "@ines:example.org", name: "Inés")],
            "weekenders" => const [
              Typer(
                userId: "@theo:example.org",
                name: "Theo Ellis",
                avatar: "grass",
              ),
              Typer(userId: "@remy:example.org", name: "Remy Diaz"),
            ],
            _ => const <Typer>[],
          },
  );

  bool _own(Event e) => e.delivery != Delivery.received;

  bool _isFirstRoute(String roomId) =>
      _people.any((p) => p.routes.first.roomId == roomId);

  @override
  Future<void> setMuted({required String roomId, required bool on}) async {
    final id = _person(roomId);
    on ? _muted.add(id) : _muted.remove(id);
    _updates.add(null);
  }

  @override
  Future<void> markUnread({required String roomId}) async {
    final id = _person(roomId);
    _unread[id] = (_unread[id] ?? 0) == 0 ? 1 : _unread[id]!;
    _updates.add(null);
  }

  @override
  String userId() => _me;
  @override
  Stream<String> startSync() async* {
    yield "running";
    yield "synced";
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
            // Group previews lead with the sender, as the seeds do.
            lastMessage: e?.senderName != null && !_own(e!)
                ? "${e.senderName!.split(" ").first}: ${e.body}"
                : e?.body,
            lastTs: e == null
                ? null
                : BigInt.from(e.time.millisecondsSinceEpoch),
            lastRead: e?.delivery == Delivery.read,
            previewSettled: true,
            network: "matrix",
            dmIdentifiers: const [],
            isDirect: p.kind == Kind.chats,
            markedUnread: false,
            invite: false,
            isSpace: false,
            isChannel: p.kind == Kind.channels,
            server: servers[r.roomId],
            isBridgeBot: false,
            favourite: false,
            // The summary carries the folder, as live ones do, so the room
            // list changes and every inbox view recomputes.
            lowPriority: _folders[p.id] == Folder.low,
            muted: _muted.contains(p.id),
            archived: _folders[p.id] == Folder.archive,
            faces: const [],
            reactions: true,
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
            readBy: e.readAt == null ? [] : ["@reader:example.org"],
            reactions: {
              ...?_tapbackDemo[e.id]?.$1,
              ?_reactions[(roomId, e.id)]: [userId()],
            },
            myReactions: [
              ...?_tapbackDemo[e.id]?.$2.keys,
              ?_reactions[(roomId, e.id)],
            ],
            reactionStates: {
              for (final MapEntry(:key, :value)
                  in _tapbackDemo[e.id]?.$2.entries ??
                      <MapEntry<String, Tapback>>[])
                key: value.step,
              ?_reactions[(roomId, e.id)]: "sent",
            },
            reactionBridge: const {},
            tapbacks: _tapbackDemo[e.id]?.$2 ?? const {},
            delivery: e.delivery == Delivery.received ? null : "sent",
            readReceipts: [
              if (e.readAt case final t?)
                ReadReceipt(
                  userId: "@reader:example.org",
                  ts: BigInt.from(t.millisecondsSinceEpoch),
                ),
            ],
            id: e.id,
            sender: e.delivery != Delivery.received
                ? userId()
                : e.sender ?? '@${e.id.split('-').first}:example.org',
            senderName: e.senderName,
            senderAvatar: e.senderAvatar,
            body: e.body,
            ts: BigInt.from(e.time.millisecondsSinceEpoch),
            isOwn: e.delivery != Delivery.received,
            kind: e.geo != null
                ? "location"
                : e.media != null
                ? ((e.media!.mimetype ?? "").startsWith("video/")
                      ? "video"
                      : "image")
                : "text",
            media: e.media,
            eventId: e.eventId ?? e.id,
            replyTo: e.reply?.eventId,
            reply: e.reply,
            geoUri: e.geo,
            html: e.html,
            sendState: e.delivery != Delivery.received ? "sent" : null,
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
  Future<void> fillPreviews() async {}
  @override
  Future<void> recover({required String recoveryKey}) async =>
      throw UnsupportedError("Recovery is unavailable in preview.");
  @override
  Future<String?> ownAvatar() async => null;
  @override
  Future<E2eeStatus> e2EeStatus() async => const E2eeStatus(
    deviceId: "PREVIEW",
    recovery: "unknown",
    backup: "unknown",
    crossSigningComplete: false,
    deviceVerified: false,
  );
  // The preview has no other devices, no history to recover, no sync to
  // hold back and nothing to notify about.
  @override
  DeviceVerification? get verification => null;
  @override
  List<int>? historyProgress() => null;
  @override
  void resumeAfterPaint() {}
  @override
  Stream<InAppNotice> get notices => const Stream.empty();
  @override
  Future<void> sendTyping({
    required String roomId,
    required bool typing,
  }) async {}
  @override
  Future<void> markRead({required String roomId, bool private = false}) async {
    for (final p in _people) {
      if (p.routes.any((r) => r.roomId == roomId)) _unread[p.id] = 0;
    }
    _updates.add(null);
  }

  @override
  Future<void> reply({
    required String roomId,
    required String itemId,
    required String body,
  }) => sendText(roomId: roomId, body: body);
  @override
  Future<void> redact({required String roomId, required String itemId}) =>
      edit(roomId: roomId, itemId: itemId, body: "Message removed");
  @override
  Future<void> hideForMe({
    required String roomId,
    required String itemId,
  }) async {
    for (final events in _events.values) {
      events.removeWhere((e) => e.roomId == roomId && e.id == itemId);
    }
    _updates.add(null);
  }

  @override
  Future<void> retry({required String roomId, required String itemId}) async {}
  @override
  Future<void> retryReaction({
    required String roomId,
    required String itemId,
    required String key,
  }) async {}
  @override
  Future<void> cancel({required String roomId, required String itemId}) async {}
  @override
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,
    int? durationMs,
  }) async =>
      throw UnsupportedError("Media sending is unavailable in preview.");

  /// Previews for the demo articles; anything else has none.
  @override
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  }) async {
    final uri = Uri.parse(url);
    if (uri.host != "www.androidauthority.com") return null;
    return (
      url: Uri.parse(url.split("?").first),
      removed: [...uri.queryParameters.keys],
      lookalike: null,
      title:
          "Google Messages for web could get a new UI, RCS group "
          "controls, and mentions",
      siteName: "Android Authority",
      image: Uint8List.fromList(await mediaBytes(source: "launch")),
      icon: null,
    );
  }

  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async => (await rootBundle.load(
    "assets/media/${source.contains(".") ? source : "$source.jpg"}",
  )).buffer.asUint8List();

  @override
  Future<void> edit({
    required String roomId,
    required String itemId,
    required String body,
  }) async {
    for (final events in _events.values) {
      final i = events.indexWhere((e) => e.roomId == roomId && e.id == itemId);
      if (i < 0) continue;
      final e = events[i];
      events[i] = (
        id: e.id,
        roomId: e.roomId,
        time: e.time,
        body: body.trim(),
        delivery: e.delivery,
        readAt: e.readAt,
        reactions: e.reactions,
        media: e.media,
        reply: e.reply,
        readers: e.readers,
        rejected: e.rejected,
        myReactions: e.myReactions,
        tapbacks: e.tapbacks,
        eventId: e.eventId,
        geo: e.geo,
        html: e.html,
        sender: e.sender,
        senderName: e.senderName,
        senderAvatar: e.senderAvatar,
        kind: "text",
        edited: false,
      );
    }
    _updates.add(null);
  }

  @override
  Future<void> sendText({required String roomId, required String body}) async =>
      _append(roomId, body);

  @override
  Future<void> sendLocation({
    required String roomId,
    required String body,
    required String geoUri,
  }) async => _append(roomId, body, geoUri);

  void _append(String roomId, String body, [String? geo]) {
    final p = _people.singleWhere(
      (p) => p.routes.any((e) => e.roomId == roomId),
    );
    if (body.trim().isEmpty) return;
    // Activity brings an archived chat back, as in Beeper.
    if (_folders[p.id] == Folder.archive) _folders.remove(p.id);
    final transactionId = "preview-${_sequence++}";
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
      reactions: const <String, List<String>>{},
      media: null,
      reply: null,
      readers: const <ReadReceipt>[],
      rejected: null,
      myReactions: const <String, String>{},
      tapbacks: const <String, Tapback>{},
      eventId: null,
      geo: geo,
      html: null,
      sender: null,
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
    ));
    _updates.add(null);
  }
}
