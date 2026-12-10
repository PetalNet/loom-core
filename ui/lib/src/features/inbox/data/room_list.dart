import "dart:async";
import "dart:convert";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/experimental/persist.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../providers.dart";
import "../../../../style.dart";
import "../../session/domain/session.dart";

part "room_list.g.dart";

/// The room list, cached on the device so the inbox paints before sync.
@Riverpod(retry: noRetry)
class RoomList extends _$RoomList {
  @override
  Stream<IList<RoomSummary>> build(LoomSession session) {
    ref.retainSession(session);
    if (ref.watch(cacheStorageProvider) case final storage?) {
      persist(
        storage,
        key: "rooms.${session.userId()}",
        options: offlineCache,
        encode: (rooms) => jsonEncode([for (final r in rooms) _room(r)]),
        decode: (raw) => [
          for (final m in jsonDecode(raw) as List)
            _roomFrom(m as Map<String, Object?>),
        ].lock,
      );
    }
    final ready = Completer<void>();
    ref.listen(syncStatusProvider(session), (_, status) {
      if (ready.isCompleted) return;
      if (status.value case "running" || "synced") ready.complete();
    }, fireImmediately: true);
    return Stream.fromFuture(ready.future).asyncExpand(
      (_) => ref.mounted
          ? applyEdits(snapshots(session.rooms())).map((r) => r.lock)
          : const Stream.empty(),
    );
  }
}

Map<String, Object?> _room(RoomSummary r) => {
  "id": r.id,
  "name": r.name,
  "sender": r.lastSender,
  "body": r.lastMessage,
  "ts": r.lastTs?.toInt(),
  "ps": r.previewSettled,
  "read": r.lastRead,
  "unread": r.unread.toInt(),
  "e2ee": r.encrypted,
  "net": r.network,
  "ids": r.dmIdentifiers,
  "dm": r.isDirect,
  "mu": r.markedUnread,
  "inv": r.invite,
  "space": r.isSpace,
  "chan": r.isChannel,
  "srv": r.server,
  "bot": r.isBridgeBot,
  "fav": r.favourite,
  "low": r.lowPriority,
  "po": r.pinOrder,
  "mute": r.muted,
  "arch": r.archived,
  "local": r.localBridge,
  "react": r.reactions,
  "av": r.avatar,
  "faces": [
    for (final f in r.faces) {"u": f.userId, "n": f.name, "a": f.avatar},
  ],
};

RoomSummary _roomFrom(Map<String, Object?> m) => RoomSummary(
  id: m["id"]! as String,
  name: m["name"]! as String,
  lastSender: m["sender"] as String?,
  lastMessage: m["body"] as String?,
  lastTs: switch (m["ts"]) {
    final int t => BigInt.from(t),
    _ => null,
  },
  // Caches from before #330 lack it; the live list corrects it.
  previewSettled: m["ps"] as bool? ?? true,
  lastRead: m["read"] == true,
  unread: BigInt.from(m["unread"]! as int),
  encrypted: m["e2ee"]! as bool,
  network: m["net"] as String? ?? "matrix",
  dmIdentifiers: [...?(m["ids"] as List?)?.cast<String>()],
  isDirect: m["dm"] as bool? ?? false,
  markedUnread: m["mu"] as bool? ?? false,
  invite: m["inv"] as bool? ?? false,
  isSpace: m["space"] as bool? ?? false,
  isChannel: m["chan"] as bool? ?? false,
  server: m["srv"] as String?,
  isBridgeBot: m["bot"] as bool? ?? false,
  favourite: m["fav"] as bool? ?? false,
  lowPriority: m["low"] as bool? ?? false,
  pinOrder: (m["po"] as num?)?.toDouble(),
  muted: m["mute"] as bool? ?? false,
  archived: m["arch"] as bool? ?? false,
  localBridge: m["local"] as String?,
  reactions: m["react"] as bool? ?? true,
  avatar: m["av"] as String?,
  faces: [
    for (final f
        in (m["faces"] as List?)?.cast<Map<String, Object?>>() ??
            const <Map<String, Object?>>[])
      Typer(
        userId: f["u"]! as String,
        name: f["n"]! as String,
        avatar: f["a"] as String?,
      ),
  ],
);
