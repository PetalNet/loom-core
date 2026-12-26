import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/hooks_riverpod.dart"
    show ProviderListenableSelect;
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../networks/registry.dart" show roomMapProvider;
import "../../people/application/address_book.dart";
import "../../people/application/people.dart";
import "../../people/domain/app_profile.dart";
import "../../session/domain/session.dart";
import "../domain/room_events.dart";
import "../domain/sender_label.dart";
import "../presentation/message_parts.dart"
    show ReplyLine, ReplyLoop, nearbyReplyLines;
import "members.dart";
import "timeline.dart";
import "timeline_view.dart";

part "derived.g.dart";

/// What a chat derives from its snapshot once, for every row to select
/// from (#291 PR 2): a jump's flash reuses them.

/// The person's merged timeline, oldest first, without what was hidden
/// here. Like everything below, of one [thread] when given.
@riverpod
IList<Event> timelineList(
  Ref ref,
  LoomSession session,
  String personId, {
  String? room,
  ThreadRef? thread,
}) {
  if (room != null) {
    return ref
        .watch(timelineListProvider(session, personId, thread: thread))
        .where((e) => e.roomId == room)
        .toIList();
  }
  final ISet<RowKey> hidden = ref.watch(
    timelineViewProvider(
      session,
      personId,
      thread: thread,
    ).select((v) => v.hidden),
  );
  final IList<Event> all =
      ref
          .watch(mergedConversationProvider(session, personId, thread: thread))
          .value ??
      const IListConst<Event>([]);
  bool shown(Event e) => !hidden.contains((e.roomId, e.id)) && !_blank(e);
  return all.every(shown) ? all : all.where(shown).toIList();
}

/// A notice with no text draws nothing, so it gets no row: every row in the
/// list has to keep the dividers on either side of it apart.
bool _blank(Event e) =>
    e.delivery == Delivery.system && e.kind != "utd" && e.body.trim().isEmpty;

/// D4 chip order: the network with the newest message first. Typing never
/// reorders; only a message does.
@riverpod
IList<Endpoint> chipOrder(Ref ref, LoomSession session, String personId) {
  final Contact? person = ref
      .watch(contactsProvider(session))
      .value
      ?.where((p) => p.id == personId)
      .firstOrNull;
  if (person == null) return const IListConst([]);
  // The contact projection also drives pin badges. A partially loaded
  // timeline (especially missing a split route) must never reorder them.
  return person.routes.toIList();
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
  String personId, {
  String? room,
  ThreadRef? thread,
}) {
  final Contact? person = ref
      .watch(contactsProvider(session))
      .value
      ?.where((p) => p.id == personId)
      .firstOrNull;
  final List<Event> list = ref
      .watch(
        timelineListProvider(session, personId, room: room, thread: thread),
      )
      .unlockView;
  // Only whether each route is a DM or group, not every room's update.
  final ISet<String> groupRooms = ref.watch(
    roomMapProvider(session).select(
      (rooms) => ISet({
        for (final r in person?.routes ?? const <Endpoint>[])
          if ((thread == null || r.roomId == thread.room) &&
              rooms.value?[r.roomId]?.isDirect == false)
            r.roomId,
      }),
    ),
  );
  final bool direct = person != null && groupRooms.isEmpty;
  // Readers' names and photos come from the room's members (#34), in DMs
  // too: bridge bots and service accounts send receipts, and a DM would
  // otherwise name each of them after the person ("Seen by Petra and
  // Petra", Eli 12-08). Once the members are known, only they count.
  final Map<(String, String), List<ReadReceipt>> facesAt = seenAt(
    list,
    groupRooms: groupRooms.unlockView,
    self: session.userId(),
  );
  final Map<String, IList<Typer>?> members = {
    for (final (roomId, _) in facesAt.keys)
      roomId: ref.watch(shownMembersProvider((session, roomId))),
  };
  for (final (String, String) key in facesAt.keys.toList()) {
    final IList<Typer>? people = members[key.$1];
    if (people == null) continue;
    final List<ReadReceipt> readers = facesAt[key]!
      ..retainWhere((r) => people.any((p) => p.userId == r.userId));
    if (readers.isEmpty) facesAt.remove(key);
  }
  // A reader's name: their room member name, else the name on their
  // messages here, else in a DM the person's, else the ID's localpart. A
  // group's own name is never a reader's (#34).
  final Profiles profiles = ref.watch(profilesProvider(session));
  RowReader reader(String roomId, ReadReceipt r) {
    final Typer? member = members[roomId]
        ?.where((p) => p.userId == r.userId)
        .firstOrNull;
    return (
      receipt: r,
      name:
          member?.name ??
          profiles[r.userId]?.name ??
          list.reversed
              .where((e) => e.sender == r.userId && e.senderName != null)
              .firstOrNull
              ?.senderName ??
          (direct ? person.name : formatSenderId(r.userId)),
      avatar: member?.avatar ?? profiles[r.userId]?.avatar,
    );
  }

  final Event? last = list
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
  String personId, {
  String? room,
  ThreadRef? thread,
}) {
  final List<Event> list = ref
      .watch(
        timelineListProvider(session, personId, room: room, thread: thread),
      )
      .unlockView;
  // Only which of the timeline's rooms are groups, not every room's update.
  final Set<String> ids = {for (final e in list) e.roomId};
  final ISet<String> groups = ref.watch(
    roomMapProvider(session).select(
      (rooms) => ISet({
        for (final id in ids)
          if (rooms.value?[id]?.isDirect == false) id,
      }),
    ),
  );
  final Map<(String, String?), int> originals = {
    for (final (i, e) in list.indexed)
      if (e.eventId != null && e.delivery != Delivery.system)
        (e.roomId, e.eventId): i,
  };
  // The line runs in the face column, which only incoming group
  // bubbles have; a reply to yours starts at a ring across from it.
  final List<ReplyLine> lines = nearbyReplyLines(
    list,
    gutter: (e) => e.delivery == Delivery.received && groups.contains(e.roomId),
    ringed: (e) =>
        e.delivery != Delivery.received &&
        e.delivery != Delivery.system &&
        groups.contains(e.roomId),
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
    final String room = list[i].roomId;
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
        final int? original = originals[(e.roomId, e.reply?.eventId)];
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
