import "dart:collection";
import "dart:convert";

import "package:collection/collection.dart";

import "../../../../style.dart";
import "../../session/domain/session.dart";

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
          kind: "text",
          edited: false,
        ),
      ));
    }
    return rows..sort(
      (a, b) => rank[a.latest.roomId]!.compareTo(rank[b.latest.roomId]!),
    );
  }
}
