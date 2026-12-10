import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";
import "../../../../message_parts.dart" show ReplyLine, nearbyReplyLines;
import "../../../../providers.dart";
import "../../../../tapback.dart";
import "members.dart";

part "timeline_row.g.dart";

/// A timeline row: its room and item ID.
typedef RowKey = (String roomId, String id);

/// The row a `ProviderScope` around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.
@Riverpod(dependencies: [])
RowKey currentRowKey(Ref ref) => throw UnimplementedError();

/// What the timeline shows besides the snapshot: the bubble whose time is
/// open, the one flashing after a jump, and those hidden here at once (the
/// core drops them from later snapshots).
typedef TimelineViewState = ({
  RowKey? expanded,
  RowKey? flash,
  ISet<RowKey> hidden,
});

@riverpod
class TimelineView extends _$TimelineView {
  @override
  TimelineViewState build(LoomSession session, String personId) =>
      (expanded: null, flash: null, hidden: const ISetConst({}));

  /// Shows or hides [key]'s time.
  void toggle(RowKey key) => state = (
    expanded: state.expanded == key ? null : key,
    flash: state.flash,
    hidden: state.hidden,
  );

  void flash(RowKey? key) => state = (
    expanded: state.expanded,
    flash: key,
    hidden: state.hidden,
  );

  void hide(RowKey key, {bool hidden = true}) => state = (
    expanded: state.expanded,
    flash: state.flash,
    hidden: hidden ? state.hidden.add(key) : state.hidden.remove(key),
  );
}

/// What sits under a bubble: its open time, its delivery line, or a failed
/// tapback's retry.
typedef RowFooter = ({bool expanded, bool delivery, TapbackEntry? retry});

/// A reader under a bubble, with the name and photo to show for them.
typedef RowReader = ({ReadReceipt receipt, String name, String? avatar});

/// Everything one timeline row draws from. Rows compare by value, so a new
/// snapshot or page rebuilds only the rows whose data changed (#100).
typedef TimelineRow = ({
  Event event,
  Event? prev,
  Event? next,
  RowFooter below,
  RowFooter? above,
  ReplyLine line,

  /// The message this one replies to, when loaded, and whether it is the
  /// row right above or further up.
  Event? original,
  bool originalAbove,
  bool originalOlder,
  IList<RowReader> readers,
  DateTime? read,
  bool flash,

  /// The person has more than one other reader possible, or none.
  bool group,
  bool groupRoom,
  bool? reactions,
  bool merged,
  Network network,
});

/// Every row of a person's merged timeline, by key, derived once per
/// snapshot (#291).
@riverpod
IMap<RowKey, TimelineRow> timelineRows(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final person = ref
      .watch(contactsProvider(session))
      .where((p) => p.id == personId)
      .firstOrNull;
  if (person == null) return const IMapConst({});
  final view = ref.watch(timelineViewProvider(session, personId));
  final list = [
    for (final Event e
        in ref.watch(mergedConversationProvider(session, personId)).value ??
            const IListConst<Event>([]))
      if (!view.hidden.contains((e.roomId, e.id))) e,
  ];
  final rooms = {
    for (final r
        in ref.watch(roomListProvider(session)).value ??
            const IListConst<RoomSummary>([]))
      r.id: r,
  };
  final group = person.routes.any((r) => rooms[r.roomId]?.isDirect == false);
  final direct = person.routes.every((r) => rooms[r.roomId]?.isDirect == true);
  final annotations = session is EventAnnotations
      ? session as EventAnnotations
      : null;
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
          (direct
              ? person.name
              : r.userId.split(":").first.replaceFirst("@", "")),
      avatar: member?.avatar,
    );
  }

  final lastRead = list
      .where((e) => facesAt.containsKey((e.roomId, e.id)))
      .lastOrNull;
  RowFooter footer(Event e) {
    final key = (e.roomId, e.id);
    final open = view.expanded == key;
    final readers = facesAt[key]?.isNotEmpty ?? false;
    final delivery =
        e.delivery != Delivery.received &&
        !open &&
        (e.delivery == Delivery.queued ||
            e.delivery == Delivery.failed ||
            (readers && (group || e == lastRead)));
    final retry = tapbacksOf(e)
        .where(
          (t) =>
              t.mine && (t.step?.step == "failed" || (t.step?.retry ?? false)),
        )
        .firstOrNull;
    return (expanded: open, delivery: delivery, retry: retry);
  }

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
  return IMap({
    for (final (i, e) in list.indexed)
      (e.roomId, e.id): () {
        final prev = i > 0 ? list[i - 1] : null;
        final original = originals[(e.roomId, e.reply?.eventId)];
        return (
          event: e,
          prev: prev,
          next: i + 1 < list.length ? list[i + 1] : null,
          below: footer(e),
          above: prev == null ? null : footer(prev),
          line: lines[i],
          original: original == null ? null : list[original],
          originalAbove: original == i - 1,
          originalOlder: original != null && original < i,
          readers: IList([
            for (final r in facesAt[(e.roomId, e.id)] ?? const <ReadReceipt>[])
              reader(e.roomId, r),
          ]),
          read: annotations?.readTime(e.roomId, e.id) ?? e.readAt,
          flash: view.flash == (e.roomId, e.id),
          group: group,
          groupRoom: rooms[e.roomId]?.isDirect == false,
          reactions: rooms[e.roomId]?.reactions,
          merged: person.routes.length > 1,
          network: person.routes
              .firstWhere(
                (r) => r.roomId == e.roomId,
                orElse: () => person.routes.first,
              )
              .network,
        );
      }(),
  });
}
