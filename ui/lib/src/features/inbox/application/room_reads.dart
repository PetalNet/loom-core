import "dart:async";
import "dart:convert";
import "dart:ui";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/experimental/persist.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:hooks_riverpod/misc.dart"
    show KeepAliveLink, NotifierProviderFamily;

import "../../../shared/storage.dart";
import "../../ghost/ghost_store.dart";
import "../../networks/registry.dart";
import "../../push/application/push.dart";
import "../../session/domain/session.dart";
import "../../settings/application/control.dart";

/// How far a read whose badge is already hidden has got.
enum PendingRead {
  sending,

  /// It waits on this device for a connection (#462).
  waiting,
}

final NotifierProviderFamily<RoomReads, Map<String, PendingRead>, LoomSession>
roomReadsProvider = NotifierProvider.autoDispose
    .family<RoomReads, Map<String, PendingRead>, LoomSession>(RoomReads.new);

Future<void> markRoomRead(WidgetRef ref, LoomSession session, String id) =>
    ref.read(roomReadsProvider(session).notifier).mark(id);

void forgetRoomRead(WidgetRef ref, LoomSession session, String id) =>
    ref.read(roomReadsProvider(session).notifier).forget(id);

/// The parts of a room's summary that tell whether it changed since it was
/// read.
typedef _Seen = ({
  int? ts,
  String? sender,
  String? message,
  int unread,
  bool marked,
});

_Seen _seen(RoomSummary room) => (
  ts: room.lastTs?.toInt(),
  sender: room.lastSender,
  message: room.lastMessage,
  unread: room.unread.toInt(),
  marked: room.markedUnread,
);

/// A read the server has not accepted yet: the room as it was, and the event
/// it was read up to, so what comes in before the receipt goes out stays
/// unread. The event is null until the core has named it.
typedef _Read = ({_Seen seen, String? upTo});

/// A read that has hidden its badge: when, the room as it was, and whether it
/// goes through the queue.
typedef _Begun = ({int at, RoomSummary? room, bool queued});

/// The rooms whose unread badge is hidden because they were read here and the
/// server hasn't said so yet. A new message, another device marking the room
/// unread, a refusal or expiry restores the SDK's badge.
///
/// A read made without a connection is kept on the device, and its receipt
/// goes out once there is one (#462). Ghost Mode and the private receipts
/// setting count as they are then.
class RoomReads extends Notifier<Map<String, PendingRead>> {
  new(this._session);
  final LoomSession _session;
  final _hidden = <String, _Seen>{};
  final _queue = <String, _Read>{};
  final _sending = <String>{};
  final _deadlines = <String, Timer>{};
  Timer? _flushing;
  bool _connected = false;
  late final Storage<String, String>? _storage = ref.read(cacheStorageProvider);
  late final _key = "reads.${_session.userId()}";

  @override
  Map<String, PendingRead> build() {
    ref.onDispose(() {
      _flushing?.cancel();
      for (final Timer timer in _deadlines.values) {
        timer.cancel();
      }
    });
    _load();
    if (ref.read(unifiedRoomsProvider(_session)).value case final rooms?) {
      _settle(rooms);
    }
    ref.listen(unifiedRoomsProvider(_session), (_, next) {
      if (next.value case final rooms? when _settle(rooms)) _changed();
    });
    var built = false;
    final NetworkAdapter matrix = ref
        .read(networkRegistryProvider(_session))
        .adapters
        .firstWhere((a) => !a.deviceOnly);
    final VoidCallback stop = matrix.chat.listenConnection(ref, (link) {
      final connected = link == .connected;
      final bool before = _connected;
      _connected = connected;
      if (connected) _flushIn(const Duration(seconds: 1));
      // The current status is reported before build returns.
      if (built && before != connected && _queue.isNotEmpty) _changed();
    });
    ref.onDispose(stop);
    built = true;
    return _state();
  }

  Map<String, PendingRead> _state() => {
    for (final id in _hidden.keys)
      id: _queue.containsKey(id) && !(_connected && _sending.contains(id))
          ? PendingRead.waiting
          : PendingRead.sending,
  };

  void _changed() {
    if (!ref.mounted) return;
    state = _state();
    final Storage<String, String>? storage = _storage;
    if (storage == null) return;
    unawaited(
      Future.sync(
        () => _queue.isEmpty
            ? storage.delete(_key)
            : storage.write(_key, _encode(), offlineCache),
      ).catchError((Object _) {}),
    );
  }

  String _encode() => jsonEncode({
    for (final MapEntry(:key, value: (:seen, :upTo)) in _queue.entries)
      key: {
        "to": upTo,
        "ts": seen.ts,
        "s": seen.sender,
        "m": seen.message,
        "n": seen.unread,
        "mu": seen.marked,
      },
  });

  void _load() {
    if (_storage?.read(_key) case final PersistedData<String> saved) {
      for (final MapEntry(:key, :value)
          in (jsonDecode(saved.data) as Map<String, Object?>).entries) {
        final m = value! as Map<String, Object?>;
        final ({
          bool marked,
          String? message,
          String? sender,
          int? ts,
          int unread,
        })
        seen = (
          ts: m["ts"] as int?,
          sender: m["s"] as String?,
          message: m["m"] as String?,
          unread: m["n"]! as int,
          marked: m["mu"]! as bool,
        );
        _hidden[key] = seen;
        _queue[key] = (seen: seen, upTo: m["to"] as String?);
      }
    }
  }

  /// Drops what the room list has overtaken. Returns whether that was any.
  bool _settle(IList<RoomSummary> list) {
    if (_hidden.isEmpty && _queue.isEmpty) return false;
    final Map<String, _Seen> rooms = {
      for (final room in list) room.id: _seen(room),
    };
    final int count = _hidden.length + _queue.length;
    bool read(_Seen now) => now.unread == 0 && !now.marked;
    _hidden.removeWhere((id, before) {
      final _Seen? now = rooms[id];
      final bool done =
          now == null ||
          read(now) ||
          now.ts != before.ts ||
          now.sender != before.sender ||
          now.message != before.message ||
          now.unread > before.unread ||
          (now.marked && !before.marked);
      if (done) _deadlines.remove(id)?.cancel();
      return done;
    });
    // A new message leaves the older ones read. Reading the room on another
    // device, or marking it unread there, is later news than this read.
    _queue.removeWhere((id, before) {
      final _Seen? now = rooms[id];
      return now != null && (read(now) || (now.marked && !before.seen.marked));
    });
    return _hidden.length + _queue.length != count;
  }

  /// The event a read that waits for a connection goes up to.
  String? waitingUpTo(String id) => _queue[id]?.upTo;

  void forget(String id) {
    _deadlines.remove(id)?.cancel();
    final hidden = _hidden.remove(id) != null;
    if (_queue.remove(id) != null || hidden) _changed();
  }

  Future<void> mark(String id) async {
    final _Begun? begun = _begin(id);
    if (begun == null) return;
    _changed();
    // The others go out at once: with nobody watching the reads, this is gone
    // after any wait.
    if (begun.queued) {
      await _name(id);
      if (!ref.mounted) return;
      _changed();
    }
    await _finish(id, begun);
  }

  /// Marks every one of [ids] read. Their badges go together, and each room is
  /// read up to what is in it now, however long its turn takes. Returns the
  /// rooms whose read was refused.
  Future<Set<String>> markAll(Iterable<String> ids) async {
    // Until the last has gone out, also once nobody watches the reads.
    final KeepAliveLink alive = ref.keepAlive();
    try {
      final begun = <String, _Begun>{};
      for (final String id in ids.toSet()) {
        if (_begin(id) case final begin?) begun[id] = begin;
      }
      _changed();
      await _inTurn(begun.keys, (id) async {
        // One with news since then is no longer the room that was read.
        if (_hidden.containsKey(id)) await _name(id);
      });
      _changed();
      final refused = <String>{};
      await _inTurn(begun.keys, (id) async {
        if (!ref.mounted || _held(id)) return;
        try {
          await _finish(id, begun[id]!);
        } on Object {
          refused.add(id);
        }
      });
      return refused;
    } finally {
      alive.close();
    }
  }

  /// Runs [each] for all of [ids], a few at a time.
  static Future<void> _inTurn(
    Iterable<String> ids,
    Future<void> Function(String id) each,
  ) async {
    final Iterator<String> left = ids.iterator;
    Future<void> worker() async {
      while (left.moveNext()) {
        await each(left.current);
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) worker()]);
  }

  /// Hides the badge of [id] and queues its read, for [_changed] to tell.
  /// Null if Ghost Mode keeps the room unread.
  _Begun? _begin(String id) {
    if (ref.read(ghostProvider(_session)).isRoomProtected(id)) {
      ref.read(controlProvider(_session)).record(id, "Skipped · Ghost Mode");
      return null;
    }
    ref.read(controlProvider(_session)).record(id, "Pending");
    final int at = DateTime.now().millisecondsSinceEpoch;
    final RoomSummary? room = ref
        .read(unifiedRoomsProvider(_session))
        .value
        ?.where((r) => r.id == id)
        .firstOrNull;
    if (room != null && (room.unread > BigInt.zero || room.markedUnread)) {
      _deadlines.remove(id)?.cancel();
      final _Seen seen = _hidden[id] = _seen(room);
      final NetworkAdapter adapter = ref
          .read(networkRegistryProvider(_session))
          .forRoom(id);
      if (!adapter.deviceOnly) _queue[id] = (seen: seen, upTo: null);
    }
    final bool queued = _queue.containsKey(id);
    if (queued) _sending.add(id);
    return (at: at, room: room, queued: queued);
  }

  /// Has the core name the event that a queued read goes up to.
  Future<void> _name(String id) async {
    final _Read? read = _queue[id];
    if (read == null) return;
    String? upTo;
    try {
      upTo = await _session.newestEvent(roomId: id);
    } on Object {
      // Without it, the read only goes out while the room is unchanged.
    }
    if (_queue[id] == read) _queue[id] = (seen: read.seen, upTo: upTo);
  }

  Future<void> _finish(String id, _Begun begun) async {
    final Control prefs = ref.read(controlProvider(_session));
    final NetworkAdapter adapter = ref
        .read(networkRegistryProvider(_session))
        .forRoom(id);
    if (begun.queued) {
      if (_connected) {
        await _send(id);
      } else {
        _sending.remove(id);
        prefs.record(id, "Waiting for a connection");
        _changed();
      }
    } else {
      try {
        await adapter.markRead(id, begun.room);
      } on Object {
        prefs.record(id, "Failed");
        if (ref.mounted) forget(id);
        rethrow;
      }
      prefs.record(
        id,
        adapter.deviceOnly ? "Read on this device" : "Accepted · awaiting sync",
      );
      if (ref.mounted) _expect(id);
    }
    // A notification cleanup failure must never cause a second receipt.
    if (adapter.deviceOnly) return;
    unawaited(dismissRoom(id, startedAtMs: begun.at).catchError((Object _) {}));
  }

  /// The room list should follow an accepted read soon.
  void _expect(String id) {
    if (!_hidden.containsKey(id)) return;
    _deadlines.remove(id)?.cancel();
    _deadlines[id] = Timer(const Duration(seconds: 20), () => forget(id));
  }

  /// Sends a queued read. Throws, and gives the badge back, if the server
  /// refuses it.
  Future<void> _send(String id) async {
    final _Read? read = _queue[id];
    if (read == null) {
      // The room list has overtaken it.
      _sending.remove(id);
      return;
    }
    final Control prefs = ref.read(controlProvider(_session));
    final NetworkAdapter adapter = ref
        .read(networkRegistryProvider(_session))
        .forRoom(id);
    if (_sending.add(id)) _changed();
    try {
      await adapter.markRead(id, null, upTo: read.upTo);
      prefs.record(id, "Accepted · awaiting sync");
      if (_queue[id] == read) _queue.remove(id);
      if (ref.mounted) _expect(id);
    } on ServerUnreachable {
      prefs.record(id, "Waiting for a connection");
      if (ref.mounted) _flushIn(const Duration(seconds: 30));
    } on Object {
      prefs.record(id, "Failed");
      if (ref.mounted) forget(id);
      rethrow;
    } finally {
      _sending.remove(id);
      _changed();
    }
  }

  void _flushIn(Duration delay) {
    if (_queue.isEmpty) return;
    _flushing?.cancel();
    // On reconnecting, the first sync's room list gets here just after the
    // status does.
    _flushing = Timer(delay, _flush);
  }

  void _flush() {
    if (!_connected) return;
    unawaited(
      _inTurn([..._queue.keys], (id) async {
        if (!ref.mounted || !_connected || _sending.contains(id)) return;
        if (!_queue.containsKey(id) || _held(id)) return;
        try {
          await _send(id);
        } on Object {
          // Its badge is back.
        }
      }),
    );
  }

  /// Drops the queued read of [id] if it must not go out after all, which can
  /// turn out while it waits. Returns whether it did.
  bool _held(String id) {
    if (ref.read(ghostProvider(_session)).isRoomProtected(id)) {
      ref.read(controlProvider(_session)).record(id, "Skipped · Ghost Mode");
    } else if (_queue[id] case (upTo: null, seen: _)
        when !_hidden.containsKey(id)) {
      // The newest event is no longer the one that was read.
    } else {
      return false;
    }
    _sending.remove(id);
    forget(id);
    return true;
  }
}
