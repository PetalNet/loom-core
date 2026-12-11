import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/hooks_riverpod.dart"
    show ProviderListenableSelect;
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";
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

/// The loaded original of a reply and the direction to scroll to reach it.
typedef RowReply = ({Event original, bool older});

typedef ReplyPlacement = ({
  ReplyQuote? preview,
  RowReply? target,
  bool upper,
  bool lower,
});

/// OpenBubbles' default iOS timeline, for Loom's single-part events.
/// OpenBubbles stores the thread originator at send time. Resolve already
/// loaded reply-to-reply relations to that same root without changing them.
@riverpod
IMap<RowKey, ReplyPlacement> replyPlacements(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final list = ref.watch(timelineListProvider(session, personId)).unlockView;
  final originals = {
    for (final (i, e) in list.indexed)
      if (e.eventId != null && e.delivery != Delivery.system)
        (e.roomId, e.eventId): i,
  };
  final roots = <(String, String), ReplyQuote>{};
  final threads = <ReplyQuote?>[];
  for (final e in list) {
    final quote = e.delivery == Delivery.system ? null : e.reply;
    final root = quote == null
        ? null
        : roots[(e.roomId, quote.eventId)] ?? quote;
    final id = e.eventId;
    if (root != null && id != null) roots[(e.roomId, id)] = root;
    threads.add(root);
  }
  // message.dart:1458–1483: only immediate neighbors determine the line.
  // An intervening event starts a new quote/reply pair, not a routed span.
  return IMap({
    for (final (i, e) in list.indexed)
      if (e.delivery != Delivery.system)
        (e.roomId, e.id): () {
          final root = threads[i];
          final previousInThread =
              root != null &&
              i > 0 &&
              list[i - 1].roomId == e.roomId &&
              list[i - 1].delivery != Delivery.system &&
              (list[i - 1].eventId == root.eventId ||
                  threads[i - 1]?.eventId == root.eventId);
          final next = i + 1 < list.length ? list[i + 1] : null;
          final threadBelow = next == null ? null : threads[i + 1];
          final lower =
              next != null &&
              threadBelow != null &&
              next.roomId == e.roomId &&
              (e.delivery == Delivery.received) ==
                  (next.delivery == Delivery.received) &&
              threadBelow.eventId == (root?.eventId ?? e.eventId);
          final original = originals[(e.roomId, root?.eventId)];
          return (
            preview: root != null && i > 0 && !previousInThread ? root : null,
            target: original == null
                ? null
                : (original: list[original], older: original < i),
            upper: root != null && i > 0,
            lower: lower,
          );
        }(),
  });
}
