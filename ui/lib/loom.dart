import "dart:async";

import "dto.dart";
export "dto.dart";

abstract interface class LoomSession {
  String userId();
  Stream<String> startSync();
  Stream<List<RoomSummary>> rooms();
  Stream<List<TimelineEntry>> timeline({required String roomId});
  Future<bool> paginateBack({required String roomId, required int count});
  Future<void> sendText({required String roomId, required String body});
  Future<void> react({
    required String roomId,
    required String itemId,
    required String key,
  });
  Future<void> edit({
    required String roomId,
    required String itemId,
    required String body,
  });
  Future<void> recover({required String recoveryKey});
  Future<E2eeStatus> e2EeStatus();

  /// Read receipt on the room's newest event; clears its unread count.
  Future<void> markRead({required String roomId});
  Future<void> reply({
    required String roomId,
    required String itemId,
    required String body,
  });

  /// "Delete for me": hides a message on this account's devices only; the
  /// list lives in account data and nothing is sent to the room.
  Future<void> hideForMe({required String roomId, required String itemId});

  /// Removes a sent message (redaction) for everyone.
  Future<void> redact({required String roomId, required String itemId});

  /// Re-sends a failed message with its original transaction ID, so a send
  /// that actually reached the server is never duplicated.
  Future<void> retry({required String roomId, required String itemId});

  /// Drops a failed or queued message that has not gone out.
  Future<void> cancel({required String roomId, required String itemId});
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,
  });

  /// Downloaded and decrypted bytes for `MediaInfo.source` or `.thumbnail`.
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
  });
}

/// Reset is a splice replacing the entire vector. Future SDK deltas can enter
/// here without changing screens, person merging or stream ownership.
typedef ListEdit<T> = ({int index, int remove, List<T> insert});
Stream<ListEdit<T>> snapshots<T>(Stream<List<T>> source) =>
    Stream.multi((sink) {
      var length = 0;
      final sub = source.listen(
        (items) {
          sink.add((index: 0, remove: length, insert: items));
          length = items.length;
        },
        onError: sink.addError,
        onDone: sink.close,
      );
      sink.onCancel = sub.cancel;
    });

Stream<List<T>> applyEdits<T>(Stream<ListEdit<T>> edits) =>
    Stream.multi((sink) {
      final values = <T>[];
      final sub = edits.listen(
        (e) {
          values.replaceRange(e.index, e.index + e.remove, e.insert);
          sink.add(List.unmodifiable(values));
        },
        onError: sink.addError,
        onDone: sink.close,
      );
      sink.onCancel = sub.cancel;
    });

enum Network {
  matrix("Matrix"),
  chat("Google Chat"),
  discord("Discord");

  new(this.label);

  final String label;
}

enum Kind { chats, channels, agents }

enum Folder { inbox, archive, low }

enum Delivery { received, sent, delivered, read, queued, failed, system }

typedef Endpoint = ({String roomId, Network network, String handle});
typedef Contact = ({String id, String name, List<Endpoint> routes, Kind kind});
typedef Event = ({
  String id,
  String roomId,
  String body,
  DateTime time,
  Delivery delivery,
  DateTime? readAt,
  Map<String, int> reactions,
  MediaInfo? media,
  ReplyQuote? reply,

  /// Readers whose read receipt sits on this event (their latest read).
  List<ReadReceipt> readers,

  /// Set when the bridge rejected this message for good (FAIL_PERMANENT):
  /// its reason, shown instead of "Tap to retry".
  String? rejected,

  /// This account's reactions by key: sending, sent, delivered, failed or
  /// failed_permanent.
  Map<String, String> myReactions,
});
typedef ThreadRow = ({
  Contact contact,
  Event latest,
  int unread,
  bool pinned,
  Folder folder,
});

class PeopleBook {
  new(this.contacts, this.pins, this.folders, {this.fromRooms = false});
  final List<Contact> contacts;
  final Set<String> pins;
  final Map<String, Folder> folders;
  final bool fromRooms;
  List<Contact> directory(List<RoomSummary> rooms) {
    if (!fromRooms) return contacts;
    // No bridge or stable person IDs in RoomSummary yet. Never merge by name.
    return rooms
        .map(
          (r) => (
            id: r.id,
            name: r.name.isEmpty ? r.id : r.name,
            kind: Kind.chats,
            routes: [(roomId: r.id, network: Network.matrix, handle: r.id)],
          ),
        )
        .toList();
  }

  List<ThreadRow> inbox(String me, List<RoomSummary> rooms) {
    final byId = {for (final r in rooms) r.id: r};
    final rows = <ThreadRow>[];
    for (final p in directory(rooms)) {
      final group = p.routes.map((r) => byId[r.roomId]).nonNulls.toList()
        ..sort(
          (a, b) =>
              (b.lastTs ?? BigInt.zero).compareTo(a.lastTs ?? BigInt.zero),
        );
      if (group.isEmpty) continue;
      final r = group.first;
      rows.add((
        contact: p,
        pinned: pins.contains(p.id),
        folder: folders[p.id] ?? Folder.inbox,
        unread: group.fold(0, (n, r) => n + r.unread.toInt()),
        latest: (
          id: r.id,
          roomId: r.id,
          body: r.lastMessage ?? "",
          time: DateTime.fromMillisecondsSinceEpoch(r.lastTs?.toInt() ?? 0),
          delivery: r.lastSender == me ? Delivery.sent : Delivery.received,
          readAt: null,
          reactions: const <String, int>{},
          media: null,
          reply: null,
          readers: const <ReadReceipt>[],
          rejected: null,
          myReactions: const <String, String>{},
        ),
      ));
    }
    return rows..sort((a, b) => b.latest.time.compareTo(a.latest.time));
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
};

List<Event> roomEvents(String me, String roomId, List<TimelineEntry> entries) =>
    entries
        .where((e) => e.kind != "state")
        .map(
          (e) => (
            id: e.id,
            roomId: roomId,
            body: e.kind == "utd"
                ? "Unable to decrypt this message"
                : e.kind == "redacted"
                ? "Message removed"
                : e.body,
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
            reactions: e.reactions,
            media: e.media,
            reply: e.reply,
            readers: [
              for (final r in e.readReceipts)
                if (r.userId != me) r,
            ],
            rejected: e.delivery == "failed_permanent"
                ? (e.bridgeStatus?.message ??
                      e.bridgeStatus?.reason ??
                      "Not delivered")
                : null,
            myReactions: e.reactionStates,
          ),
        )
        .toList();

/// Optional event relations not exposed by the spike DTO. Keys are room + event.
abstract interface class EventAnnotations {
  DateTime? readTime(String room, String event);
}
