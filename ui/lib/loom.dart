import "package:collection/collection.dart";

import "src/features/session/domain/session.dart";

// Moved to src/features/people/domain/people_book.dart and src/features/inbox/domain/pin_order.dart; #296 step 10.32 deletes this shim.
export "src/features/inbox/domain/pin_order.dart";
export "src/features/people/domain/people_book.dart";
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
  return {
    for (final MapEntry(:key, :value) in at.entries) key: [...value.values],
  };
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
      kind: e.kind,
      edited: e.edited,
    );
    return now == was ? was! : now;
  }
}
