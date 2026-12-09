import "dart:convert";
import "dart:math" as math;

import "package:collection/collection.dart";

import "src/features/session/domain/session.dart";

// Moved to src/features/session/domain/session.dart; #296 step 10.17 deletes this shim.
export "src/features/session/domain/session.dart";

/// One person's rooms as one timeline, oldest first: a stable sort by time
/// of the rooms' events, earlier rooms first on a tie. Each room's timeline
/// almost always arrives in time order already, so this checks and merges in
/// linear time instead of sorting the whole history on every snapshot,
/// which made paging back slower the further back it went (#100).
List<Event> byTime(List<List<Event>> rooms) {
  List<Event> ordered(List<Event> room) {
    for (var i = 1; i < room.length; i++) {
      if (room[i].time.isBefore(room[i - 1].time)) {
        final at = [...room.indexed]
          ..sort((a, b) {
            final c = a.$2.time.compareTo(b.$2.time);
            return c != 0 ? c : a.$1 - b.$1;
          });
        return [for (final (_, e) in at) e];
      }
    }
    return room;
  }

  final runs = [
    for (final r in rooms)
      if (r.isNotEmpty) ordered(r),
  ];
  if (runs.length <= 1) return runs.firstOrNull ?? const [];
  final at = List.filled(runs.length, 0);
  return [
    for (var n = runs.fold(0, (n, r) => n + r.length); n > 0; n--)
      () {
        var pick = -1;
        for (final (i, r) in runs.indexed) {
          if (at[i] < r.length &&
              (pick < 0 || r[at[i]].time.isBefore(runs[pick][at[pick]].time))) {
            pick = i;
          }
        }
        return runs[pick][at[pick]++];
      }(),
  ];
}

/// Pinned rows in the order Beeper stores: each row's lowest `m.favourite`
/// tag `order` among its rooms, ascending; rows without one keep their
/// place after the ordered ones (the sort is stable).
List<ThreadRow> byPinOrder(
  List<ThreadRow> pins,
  Map<String, RoomSummary> rooms,
) {
  double at(ThreadRow r) => r.contact.routes
      .map((route) => rooms[route.roomId]?.pinOrder)
      .nonNulls
      .fold(double.infinity, math.min);
  final keyed = [for (final (i, r) in pins.indexed) (at(r), i, r)]
    ..sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2 - b.$2;
    });
  return [for (final (_, _, r) in keyed) r];
}

/// Who has read each of your messages, keyed by (room, message ID). A
/// reader's receipt sits on the newest event they read, so it counts under
/// the last of your messages at or before that event, once per user with
/// their newest read even when several receipts land in one slot.
Map<(String, String), List<ReadReceipt>> seenAt(List<Event> list) {
  final at = <(String, String), Map<String, ReadReceipt>>{};
  final lastOwnIn = <String, Event>{};
  for (final e in list) {
    if (e.delivery != Delivery.received && e.delivery != Delivery.system) {
      lastOwnIn[e.roomId] = e;
    }
    final own = lastOwnIn[e.roomId];
    if (own == null || e.readers.isEmpty) continue;
    final readers = at[(own.roomId, own.id)] ??= {};
    for (final r in e.readers) {
      final was = readers[r.userId];
      if (was == null || (r.ts ?? BigInt.zero) > (was.ts ?? BigInt.zero)) {
        readers[r.userId] = r;
      }
    }
  }
  return {for (final MapEntry(:key, :value) in at.entries) key: [...value.values]};
}

/// The identity a handle merges on: exact phone (`tel:`) or email
/// (`mailto:`) only, never usernames.
String? mergeKey(String handle) {
  final h = handle.trim().toLowerCase();
  if (h.startsWith("mailto:") && h.length > 7) return h;
  if (h.startsWith("tel:")) {
    final digits = h.substring(4).replaceAll(RegExp("[^0-9+]"), "");
    return digits.length > 4 ? "tel:$digits" : null;
  }
  return null;
}

/// Contacts combined or split by hand (#111), kept in the account data
/// `dev.petalnet.loom.people` so every device of the account agrees. Each
/// link is a set of room IDs shown as one person; an apart room never
/// merges on a shared phone number or email.
typedef PeopleLinks = ({List<Set<String>> links, Set<String> apart});

const PeopleLinks noLinks = (links: [], apart: {});

PeopleLinks parseLinks(String json) {
  final m = jsonDecode(json) as Map<String, Object?>;
  return (
    links: [
      for (final l in m["links"] as List? ?? const [])
        {...(l as List).cast<String>()},
    ],
    apart: {...(m["apart"] as List? ?? const []).cast<String>()},
  );
}

String encodeLinks(PeopleLinks p) => jsonEncode({
  "links": [for (final l in p.links) l.toList()..sort()],
  "apart": p.apart.toList()..sort(),
});

/// Shows [rooms] as one person, along with any person they were already
/// combined with by hand.
PeopleLinks combineRooms(PeopleLinks p, Set<String> rooms) {
  final joined = {...rooms};
  final rest = <Set<String>>[];
  for (final l in p.links) {
    l.any(rooms.contains) ? joined.addAll(l) : rest.add(l);
  }
  return (links: [...rest, joined], apart: p.apart.difference(joined));
}

/// Shows each of [rooms] on its own again, including rooms that shared a
/// phone number or email.
PeopleLinks splitRooms(PeopleLinks p, Set<String> rooms) => (
  links: [
    for (final l in p.links)
      if (!l.any(rooms.contains)) l,
  ],
  apart: {...p.apart, ...rooms},
);

class PeopleBook {
  new(
    this.contacts,
    this.pins,
    this.folders, {
    this.fromRooms = false,
    this.links = noLinks,
  });
  final List<Contact> contacts;
  final Set<String> pins;
  final Map<String, Folder> folders;
  final bool fromRooms;
  final PeopleLinks links;
  List<Contact> directory(List<RoomSummary> all) {
    if (!fromRooms) return contacts;
    // Spaces are containers, not chats.
    final rooms = [...all.where((r) => !r.isSpace)];
    // One person per set of DMs that share an exact phone number or email
    // (decision 8). Usernames and names never merge; groups stay their own.
    final parent = [for (var i = 0; i < rooms.length; i++) i];
    int root(int i) => parent[i] == i ? i : parent[i] = root(parent[i]);
    final owner = <String, int>{};
    for (final (i, r) in rooms.indexed) {
      if (!r.isDirect || links.apart.contains(r.id)) continue;
      for (final key in r.dmIdentifiers.map(mergeKey).nonNulls) {
        final j = owner.putIfAbsent(key, () => i);
        parent[root(i)] = root(j);
      }
    }
    // Then the people combined by hand.
    final index = {for (final (i, r) in rooms.indexed) r.id: i};
    for (final l in links.links) {
      final present = l.map((id) => index[id]).nonNulls.toList();
      for (final i in present.skip(1)) {
        parent[root(i)] = root(present.first);
      }
    }
    final groups = <int, List<RoomSummary>>{};
    for (final (i, r) in rooms.indexed) {
      (groups[root(i)] ??= []).add(r);
    }
    return [
      for (final g in groups.values)
        if (g case [final newest, ...])
          (
            // Stable while rooms reorder: keyed by the smallest room ID.
            id: g.length == 1
                ? newest.id
                : "person:${(g.map((r) => r.id).toList()..sort()).first}",
            name: newest.name.isEmpty ? newest.id : newest.name,
            // Discord guild channels belong in Channels; DMs and group
            // DMs stay in Chats.
            kind: g.any((r) => r.isChannel) ? Kind.channels : Kind.chats,
            routes: [
              for (final r in g)
                (
                  roomId: r.id,
                  network: networkOf(r.network),
                  handle: r.dmIdentifiers.firstOrNull ?? r.id,
                ),
            ],
          ),
    ];
  }

  List<ThreadRow> inbox(String me, List<RoomSummary> rooms) {
    final byId = {for (final r in rooms) r.id: r};
    // The core already lists rooms newest message first.
    // Preserve that order when selecting a merged person's preview and route.
    final rank = {for (final (i, r) in rooms.indexed) r.id: i};
    final rows = <ThreadRow>[];
    for (final p in directory(rooms)) {
      final group = p.routes.map((r) => byId[r.roomId]).nonNulls.toList()
        ..sort((a, b) => rank[a.id]!.compareTo(rank[b.id]!));
      if (group.isEmpty) continue;
      final r = group.first;
      rows.add((
        contact: p,
        // Live rows take pins and Low from the rooms' Matrix tags.
        pinned: pins.contains(p.id) || group.any((r) => r.favourite),
        folder:
            folders[p.id] ??
            (group.every((r) => r.isBridgeBot)
                ? Folder.bridges
                : group.every((r) => r.archived)
                ? Folder.archive
                : group.every((r) => r.lowPriority)
                ? Folder.low
                : Folder.inbox),
        muted: group.every((r) => r.muted),
        unread: group.fold(0, (n, r) => n + r.unread.toInt()),
        latest: (
          id: r.id,
          roomId: r.id,
          body: switch ((r.lastMessage, r.localBridge)) {
            (final text?, _) => plain(text),
            (null, final local?) => onAnotherDevice(local),
            _ => "",
          },
          time: DateTime.fromMillisecondsSinceEpoch(r.lastTs?.toInt() ?? 0),
          delivery: r.lastSender != me
              ? Delivery.received
              : r.lastRead
              ? Delivery.read
              : Delivery.sent,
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
        ),
      ));
    }
    return rows..sort(
      (a, b) => rank[a.latest.roomId]!.compareTo(rank[b.latest.roomId]!),
    );
  }
}

const _messageKinds = {
  "text",
  "notice",
  "emote",
  "image",
  "video",
  "audio",
  "file",
  "sticker",
  "location",
};

const _deep = DeepCollectionEquality();

/// Collections from two snapshots: equal by content. Most are empty, which
/// skips the generic comparison.
bool _sameIn(Object a, Object b) => switch ((a, b)) {
  (final Map<Object?, Object?> x, final Map<Object?, Object?> y)
      when x.isEmpty && y.isEmpty =>
    true,
  (final List<Object?> x, final List<Object?> y) when x.isEmpty && y.isEmpty =>
    true,
  _ => _deep.equals(a, b),
};

/// Two snapshots of one timeline entry say the same thing.
bool _sameEntry(TimelineEntry a, TimelineEntry b) =>
    a.id == b.id &&
    a.body == b.body &&
    a.ts == b.ts &&
    a.kind == b.kind &&
    a.isOwn == b.isOwn &&
    a.sender == b.sender &&
    a.senderName == b.senderName &&
    a.senderAvatar == b.senderAvatar &&
    a.sendState == b.sendState &&
    a.delivery == b.delivery &&
    a.eventId == b.eventId &&
    a.replyTo == b.replyTo &&
    a.edited == b.edited &&
    a.threadRoot == b.threadRoot &&
    a.geoUri == b.geoUri &&
    a.html == b.html &&
    a.bridgeStatus == b.bridgeStatus &&
    a.editStatus == b.editStatus &&
    a.redactionStatus == b.redactionStatus &&
    a.media == b.media &&
    a.reply == b.reply &&
    _sameIn(a.reactions, b.reactions) &&
    _sameIn(a.myReactions, b.myReactions) &&
    _sameIn(a.reactionStates, b.reactionStates) &&
    _sameIn(a.reactionBridge, b.reactionBridge) &&
    _sameIn(a.tapbacks, b.tapbacks) &&
    _sameIn(a.readBy, b.readBy) &&
    _sameIn(a.readReceipts, b.readReceipts);

/// A room's events from its timeline snapshots. Each snapshot is mostly the
/// last one again, so an entry that didn't change keeps its old event
/// without being mapped again, and its row is reused rather than rebuilt
/// (#100).
class RoomEvents {
  new(this.me, this.roomId);
  final String me;
  final String roomId;
  var _last = <String, (TimelineEntry, Event)>{};

  List<Event> call(List<TimelineEntry> entries) {
    final last = _last;
    final next = <String, (TimelineEntry, Event)>{};
    final events = <Event>[];
    for (final e in entries) {
      if (e.kind == "state") continue;
      final was = last[e.id];
      final event = was != null && _sameEntry(was.$1, e)
          ? was.$2
          : _event(e, was?.$2);
      next[e.id] = (e, event);
      events.add(event);
    }
    _last = next;
    return events;
  }

  Event _event(TimelineEntry e, Event? was) {
    // Keep the old collections when equal, so an event whose entry changed
    // elsewhere can still compare equal to the old one.
    T same<T extends Object>(T? kept, T next) =>
        kept != null && _sameIn(kept, next) ? kept : next;
    final Event now = (
      id: e.id,
      roomId: roomId,
      body: e.kind == "utd"
          ? "Unable to decrypt this message"
          : e.kind == "redacted"
          ? "Message removed"
          : plain(e.body),
      time: DateTime.fromMillisecondsSinceEpoch(e.ts.toInt()),
      delivery: !_messageKinds.contains(e.kind)
          ? Delivery.system
          : !e.isOwn
          ? Delivery.received
          : switch (e.delivery ?? e.sendState) {
              "failed" || "failed_permanent" => Delivery.failed,
              "sending" => Delivery.queued,
              _ when e.readBy.any((id) => id != me) => Delivery.read,
              "delivered" => Delivery.delivered,
              _ => Delivery.sent,
            },
      readAt: null,
      reactions: same(was?.reactions, e.reactions),
      media: e.media,
      reply: e.reply,
      readers: same(was?.readers, [
        for (final r in e.readReceipts)
          if (r.userId != me) r,
      ]),
      rejected: e.delivery == "failed_permanent"
          ? (e.bridgeStatus?.message ??
                e.bridgeStatus?.reason ??
                "Not delivered")
          : null,
      myReactions: same(was?.myReactions, e.reactionStates),
      tapbacks: same(was?.tapbacks, e.tapbacks),
      eventId: e.eventId,
      geo: e.geoUri,
      html: e.html,
      sender: e.sender,
      senderName: e.senderName,
      senderAvatar: e.senderAvatar,
    );
    return now == was ? was! : now;
  }
}
