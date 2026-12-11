import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/hooks_riverpod.dart"
    show ProviderListenableSelect;
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";
import "../../../../message_parts.dart"
    show ReplyLine, ReplyLoop, nearbyReplyLines;
import "../../../../providers.dart";
import "members.dart";
import "timeline_view.dart";

part "derived.g.dart";

/// What a chat derives from its snapshot once, for every row to select
/// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.

/// The person's merged timeline, oldest first, without what was hidden
/// here.
@riverpod
IList<Event> timelineList(Ref ref, LoomSession session, String personId) {
  final hidden = ref.watch(
    timelineViewProvider(session, personId).select((v) => v.hidden),
  );
  final all =
      ref.watch(mergedConversationProvider(session, personId)).value ??
      const IListConst<Event>([]);
  return hidden.isEmpty
      ? all
      : all.where((e) => !hidden.contains((e.roomId, e.id))).toIList();
}

/// D4 chip order: the network with the newest message first. Typing never
/// reorders; only a message does.
@riverpod
IList<Endpoint> chipOrder(Ref ref, LoomSession session, String personId) {
  final person = ref
      .watch(contactsProvider(session))
      .where((p) => p.id == personId)
      .firstOrNull;
  if (person == null) return const IListConst([]);
  final last = <String, DateTime>{
    for (final e in ref.watch(timelineListProvider(session, personId)))
      e.roomId: e.time,
  };
  final epoch = DateTime.fromMillisecondsSinceEpoch(0);
  return ([...person.routes]..sort(
        (a, b) => (last[b.roomId] ?? epoch).compareTo(last[a.roomId] ?? epoch),
      ))
      .lock;
}

/// A reader under a bubble, with the name and photo to show for them.
typedef RowReader = ({ReadReceipt receipt, String name, String? avatar});

/// Who has read up to each of your messages, with names and photos, and
/// the newest message anyone has read.
typedef TimelineReaders = ({IMap<RowKey, IList<RowReader>> at, RowKey? last});

@riverpod
TimelineReaders timelineReaders(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final person = ref
      .watch(contactsProvider(session))
      .where((p) => p.id == personId)
      .firstOrNull;
  final list = ref.watch(timelineListProvider(session, personId)).unlockView;
  final rooms = {
    for (final r
        in ref.watch(roomListProvider(session)).value ??
            const IListConst<RoomSummary>([]))
      r.id: r,
  };
  final direct =
      person?.routes.every((r) => rooms[r.roomId]?.isDirect == true) ?? false;
  // Readers' names and photos come from the room's members (#34), in DMs
  // too: bridge bots and service accounts send receipts, and a DM would
  // otherwise name each of them after the person ("Seen by Parker and
  // Parker", Eli 12-08). Once the members are known, only they count.
  final facesAt = seenAt(list);
  final members = {
    for (final (roomId, _) in facesAt.keys)
      roomId: ref.watch(roomMembersProvider(session, roomId)).value,
  };
  for (final key in facesAt.keys.toList()) {
    final people = members[key.$1];
    if (people == null) continue;
    final readers = facesAt[key]!
      ..retainWhere((r) => people.any((p) => p.userId == r.userId));
    if (readers.isEmpty) facesAt.remove(key);
  }
  // A reader's name: their room member name, else the name on their
  // messages here, else in a DM the person's, else the ID's localpart. A
  // group's own name is never a reader's (#34).
  RowReader reader(String roomId, ReadReceipt r) {
    final member = members[roomId]
        ?.where((p) => p.userId == r.userId)
        .firstOrNull;
    return (
      receipt: r,
      name:
          member?.name ??
          list.reversed
              .where((e) => e.sender == r.userId && e.senderName != null)
              .firstOrNull
              ?.senderName ??
          (direct && person != null
              ? person.name
              : r.userId.split(":").first.replaceFirst("@", "")),
      avatar: member?.avatar,
    );
  }

  final last = list
      .where((e) => facesAt.containsKey((e.roomId, e.id)))
      .lastOrNull;
  return (
    at: IMap({
      for (final MapEntry(:key, :value) in facesAt.entries)
        key: IList([for (final r in value) reader(key.$1, r)]),
    }),
    last: last == null ? null : (last.roomId, last.id),
  );
}

/// A row's place in its reply thread: the line beside it, and the message
/// it replies to when loaded, right above it or further up or down.
typedef RowReply = ({
  ReplyLine line,
  ReplyLoop? loop,
  Event? original,
  bool originalAbove,
  bool originalOlder,
});

@riverpod
IMap<RowKey, RowReply> replyLines(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final list = ref.watch(timelineListProvider(session, personId)).unlockView;
  final rooms = {
    for (final r
        in ref.watch(roomListProvider(session)).value ??
            const IListConst<RoomSummary>([]))
      r.id: r,
  };
  final originals = {
    for (final (i, e) in list.indexed)
      if (e.eventId != null && e.delivery != Delivery.system)
        (e.roomId, e.eventId): i,
  };
  // The line runs in the face column, which only incoming group
  // bubbles have; a reply to yours starts at a ring across from it.
  final lines = nearbyReplyLines(
    list,
    gutter: (e) =>
        e.delivery == Delivery.received && rooms[e.roomId]?.isDirect == false,
    ringed: (e) =>
        e.delivery != Delivery.received &&
        e.delivery != Delivery.system &&
        rooms[e.roomId]?.isDirect == false,
  );
  bool passesLeft(int i) =>
      list[i].delivery == Delivery.received &&
      lines[i].into &&
      lines[i].onward &&
      !lines[i].hook;
  final loops = <int, ReplyLoop>{};
  for (var i = 0; i < list.length; i++) {
    if (!passesLeft(i)) continue;
    final first = i;
    final room = list[i].roomId;
    while (i + 1 < list.length &&
        list[i + 1].roomId == room &&
        passesLeft(i + 1)) {
      i++;
    }
    // Leave a same-side thread straight, and never detour around an endpoint.
    if (first == 0 ||
        i + 1 == list.length ||
        list[first - 1].roomId != room ||
        list[i + 1].roomId != room ||
        list[first - 1].delivery == Delivery.received &&
            list[i + 1].delivery == Delivery.received) {
      continue;
    }
    for (var j = first; j <= i; j++) {
      loops[j] = (first: j == first, last: j == i);
    }
  }
  return IMap({
    for (final (i, e) in list.indexed)
      (e.roomId, e.id): () {
        final original = originals[(e.roomId, e.reply?.eventId)];
        return (
          line: lines[i],
          loop: loops[i],
          original: original == null ? null : list[original],
          originalAbove: original == i - 1,
          originalOlder: original != null && original < i,
        );
      }(),
  });
}
