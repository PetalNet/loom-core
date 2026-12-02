import 'dart:async';

import 'dto.dart';
export 'dto.dart';

abstract interface class LoomSession {
  String userId();
  Stream<String> startSync();
  Stream<List<RoomSummary>> rooms();
  Stream<List<TimelineEntry>> timeline({required String roomId});
  Future<bool> paginateBack({required String roomId, required int count});
  Future<void> sendText({required String roomId, required String body});
  Future<void> recover({required String recoveryKey});
  Future<E2eeStatus> e2EeStatus();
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
  matrix('Matrix'),
  chat('Google Chat'),
  discord('Discord');

  final String label;
  const Network(this.label);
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
});
typedef ThreadRow = ({
  Contact contact,
  Event latest,
  int unread,
  bool pinned,
  Folder folder,
});

class PeopleBook {
  final List<Contact> contacts;
  final Set<String> pins;
  final Map<String, Folder> folders;
  PeopleBook(this.contacts, this.pins, this.folders);
  Stream<List<ThreadRow>> inbox(LoomSession session) =>
      applyEdits(snapshots(session.rooms())).map((rooms) {
        final byId = {for (final r in rooms) r.id: r};
        final rows = <ThreadRow>[];
        for (final p in contacts) {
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
              body: r.lastMessage ?? '',
              time: DateTime.fromMillisecondsSinceEpoch(r.lastTs?.toInt() ?? 0),
              delivery: r.lastSender == session.userId()
                  ? Delivery.sent
                  : Delivery.received,
              readAt: null,
            ),
          ));
        }
        return rows..sort((a, b) => b.latest.time.compareTo(a.latest.time));
      });
  Stream<List<Event>> conversation(LoomSession session, Contact p) =>
      Stream.multi((sink) {
        final parts = <String, List<Event>>{};
        final subs = [
          for (final r in p.routes)
            applyEdits(snapshots(session.timeline(roomId: r.roomId))).listen((
              entries,
            ) {
              parts[r.roomId] = entries
                  .map(
                    (e) => (
                      id: e.id,
                      roomId: r.roomId,
                      body: e.kind == 'utd'
                          ? 'Unable to decrypt this message'
                          : e.kind == 'redacted'
                          ? 'Message removed'
                          : e.body,
                      time: DateTime.fromMillisecondsSinceEpoch(e.ts.toInt()),
                      delivery: e.kind == 'utd' || e.kind == 'redacted'
                          ? Delivery.system
                          : !e.isOwn
                          ? Delivery.received
                          : switch (e.sendState) {
                              'failed' => Delivery.failed,
                              'sending' => Delivery.queued,
                              _ => Delivery.sent,
                            },
                      readAt: null,
                    ),
                  )
                  .toList();
              if (parts.length == p.routes.length) {
                sink.add(
                  parts.values.expand((e) => e).toList()
                    ..sort((a, b) => a.time.compareTo(b.time)),
                );
              }
            }, onError: sink.addError),
        ];
        sink.onCancel = () async {
          await Future.wait(subs.map((s) => s.cancel()));
        };
      });
}

/// Optional event relations not exposed by the spike DTO. Keys are room + event.
abstract interface class EventAnnotations {
  DateTime? readTime(String room, String event);
  String? ownReaction(String room, String event);
  void toggleReaction(String room, String event, String reaction);
}
