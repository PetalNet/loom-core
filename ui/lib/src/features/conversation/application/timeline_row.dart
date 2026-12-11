import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";
import "../../../../message_parts.dart" show ReplyLine, ReplyLoop;
import "../../../../providers.dart";
import "../../../../tapback.dart";
import "derived.dart";
import "timeline_view.dart";

export "timeline_view.dart";

part "timeline_row.g.dart";

/// The row a `ProviderScope` around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.
@Riverpod(dependencies: [])
RowKey currentRowKey(Ref ref) => throw UnimplementedError();

/// What sits under a bubble: its open time, its delivery line, or a failed
/// tapback's retry.
typedef RowFooter = ({bool expanded, bool delivery, TapbackEntry? retry});

/// Everything one timeline row draws from. Rows compare by value, so a new
/// snapshot or page rebuilds only the rows whose data changed (#100).
typedef TimelineRow = ({
  Event event,
  Event? prev,
  Event? next,
  RowFooter below,
  RowFooter? above,
  ReplyLine line,
  ReplyLoop? loop,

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

/// Every row of a person's merged timeline, by key (#291). It combines the
/// snapshot's derived maps with the view state, so opening a bubble's time
/// reuses the maps and changes only the rows it touches.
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
  final list = ref.watch(timelineListProvider(session, personId)).unlockView;
  final readers = ref.watch(timelineReadersProvider(session, personId));
  final replies = ref.watch(replyLinesProvider(session, personId));
  final rooms = {
    for (final r
        in ref.watch(roomListProvider(session)).value ??
            const IListConst<RoomSummary>([]))
      r.id: r,
  };
  final group = person.routes.any((r) => rooms[r.roomId]?.isDirect == false);
  final annotations = session is EventAnnotations
      ? session as EventAnnotations
      : null;
  RowFooter footer(Event e) {
    final key = (e.roomId, e.id);
    final open = view.expanded == key;
    final read = readers.at[key]?.isNotEmpty ?? false;
    final delivery =
        e.delivery != Delivery.received &&
        !open &&
        (e.delivery == Delivery.queued ||
            e.delivery == Delivery.failed ||
            (read && (group || key == readers.last)));
    final retry = tapbacksOf(e)
        .where(
          (t) =>
              t.mine && (t.step?.step == "failed" || (t.step?.retry ?? false)),
        )
        .firstOrNull;
    return (expanded: open, delivery: delivery, retry: retry);
  }

  return IMap({
    for (final (i, e) in list.indexed)
      (e.roomId, e.id): () {
        final key = (e.roomId, e.id);
        final prev = i > 0 ? list[i - 1] : null;
        final reply = replies[key]!;
        return (
          event: e,
          prev: prev,
          next: i + 1 < list.length ? list[i + 1] : null,
          below: footer(e),
          above: prev == null ? null : footer(prev),
          line: reply.line,
          loop: reply.loop,
          original: reply.original,
          originalAbove: reply.originalAbove,
          originalOlder: reply.originalOlder,
          readers: readers.at[key] ?? const IListConst<RowReader>([]),
          read: annotations?.readTime(e.roomId, e.id) ?? e.readAt,
          flash: view.flash == key,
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
