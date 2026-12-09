import "dart:async";
import "dart:collection";
import "dart:convert";

import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:hooks_riverpod/experimental/mutation.dart";
import "package:hooks_riverpod/experimental/persist.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";
import "package:shared_preferences/shared_preferences.dart";

import "loom.dart";
import "src/features/people/application/people.dart";
import "src/features/session/application/account.dart";
import "src/shared/http.dart";
import "src/shared/provider_utils.dart";
import "src/shared/storage.dart";

export "src/features/inbox/application/inbox_rows.dart";
export "src/features/inbox/data/room_list.dart";
export "src/features/people/application/people.dart";
export "src/features/session/application/account.dart";
export "src/features/session/application/sync.dart";
export "src/features/settings/application/preferences.dart";
export "src/shared/clock.dart";
export "src/shared/http.dart";
export "src/shared/provider_utils.dart";
export "src/shared/storage.dart";

part "providers.g.dart";

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.
@Riverpod(keepAlive: true)
class WebNotifications extends _$WebNotifications {
  static const _key = "notify.web";
  @override
  bool build() => ref.watch(deviceSettingsProvider)?.getBool(_key) ?? false;
  Future<void> change({required bool enabled}) async {
    state = enabled;
    await ref.read(deviceSettingsProvider)?.setBool(_key, enabled);
  }
}

/// How long media and link previews stay after they leave the screen.
const _offScreen = Duration(seconds: 30);

/// At most this many media loads at once; the rest wait their turn, and a
/// row scrolled away before its turn never asks at all. Enough for a full
/// desktop screen of inbox faces and an open chat, so images on screen never
/// wait for each other: a smaller pool lets them in by turns, each a whole
/// homeserver round trip (about 2 s on Beeper) after the last.
const _loadsAtOnce = 48;

final class _Pool {
  int running = 0;
  final waiting = Queue<Completer<void>>();
}

@Riverpod(keepAlive: true)
_Pool _mediaPool(Ref ref) => _Pool();

/// A photo, thumbnail or file, shared by every widget showing it. The SDK's
/// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
/// this keeps the bytes only while something on screen needs them.
@Riverpod(retry: noRetry)
Future<Uint8List> mediaBytes(
  Ref ref,
  LoomSession session,
  String source, {
  int? width,
  int? height,
}) async {
  final pool = ref.read(_mediaPoolProvider);
  if (pool.running >= _loadsAtOnce) {
    final turn = Completer<void>();
    pool.waiting.add(turn);
    await turn.future;
  }
  pool.running++;
  try {
    // Scrolled away while waiting: free the turn without downloading.
    if (!ref.mounted) throw StateError("media no longer shown");
    final bytes = Uint8List.fromList(
      await session.mediaBytes(source: source, width: width, height: height),
    );
    if (ref.mounted) ref.cacheFor(_offScreen);
    return bytes;
  } finally {
    pool.running--;
    if (pool.waiting.isNotEmpty) pool.waiting.removeFirst().complete();
  }
}

/// The preview service's card for a link, kept like [mediaBytes].
@Riverpod(retry: noRetry)
Future<LinkPreview?> linkPreview(
  Ref ref,
  LoomSession session,
  String url, {
  String? shown,
}) async {
  final preview = await session.linkPreview(
    client: ref.read(httpClientProvider),
    url: url,
    shown: shown,
  );
  if (ref.mounted) ref.cacheFor(_offScreen);
  return preview;
}

/// Who is typing in one room (never this account). Disposing it when the
/// chat closes cancels the core's stream, which drops the SDK handler.
@Riverpod(retry: noRetry)
Stream<List<Typer>> typing(Ref ref, LoomSession session, String roomId) {
  ref.retainSession(session);
  return session.typing(roomId: roomId);
}

/// One room's timeline; the newest 60 events are cached for offline opening.
@Riverpod(retry: noRetry)
class Timeline extends _$Timeline {
  @override
  Stream<IList<Event>> build(LoomSession session, String roomId) {
    ref.retainSession(session);
    final me = session.userId();
    if (ref.watch(cacheStorageProvider) case final storage?) {
      persist(
        storage,
        key: "timeline.$me.$roomId",
        options: offlineCache,
        encode: (events) => jsonEncode([
          for (final e in events.reversed.take(60).toList().reversed)
            _event(e),
        ]),
        decode: (raw) => [
          for (final m in jsonDecode(raw) as List)
            _eventFrom(m as Map<String, Object?>),
        ].lock,
      );
    }
    final events = RoomEvents(me, roomId);
    // A fresh list nothing mutates later; wrapping it skips a copy of the
    // whole history on every snapshot (#100).
    return applyEdits(
      snapshots(session.timeline(roomId: roomId)),
    ).map((entries) => events(entries).lockUnsafe);
  }
}

Map<String, Object?> _event(Event e) => {
  "id": e.id,
  // Item IDs hold for one timeline session; the event ID outlives it.
  "eid": e.eventId,
  "room": e.roomId,
  "body": e.body,
  "ts": e.time.millisecondsSinceEpoch,
  "d": e.delivery.name,
  "rs": e.reactions,
  "s": e.sender,
  "sn": e.senderName,
  "sa": e.senderAvatar,
};

Event _eventFrom(Map<String, Object?> m) => (
  id: m["id"]! as String,
  roomId: m["room"]! as String,
  body: m["body"]! as String,
  time: DateTime.fromMillisecondsSinceEpoch(m["ts"]! as int),
  delivery: Delivery.values.byName(m["d"]! as String),
  readAt: null,
  // Older caches stored counts under "r"; they reload without reactions.
  reactions: {
    for (final MapEntry(:key, :value)
        in (m["rs"] as Map<String, Object?>? ?? {}).entries)
      key: (value! as List<Object?>).cast<String>(),
  },
  media: null,
  reply: null,
  readers: const <ReadReceipt>[],
  rejected: null,
  myReactions: const <String, String>{},
  tapbacks: const <String, Tapback>{},
  eventId: m["eid"] as String?,
  geo: null,
  html: null,
  sender: m["s"] as String?,
  senderName: m["sn"] as String?,
  senderAvatar: m["sa"] as String?,
);

/// The bridge doesn't expose the SDK draft store yet. Use the same device
/// settings as the timeline cache; reply context is scoped to the send route.
class RoomDrafts {
  const new(this.prefs, this.user);
  final SharedPreferences? prefs;
  final String user;
  String _key(String room) => "draft.${jsonEncode([user, room])}";

  ({String text, Event? reply}) read(String room) {
    final raw = prefs?.getString(_key(room));
    if (raw != null) {
      final m = jsonDecode(raw) as Map<String, Object?>;
      final reply = m["reply"] as Map<String, Object?>?;
      return (
        text: m["text"]! as String,
        // A reply saved without its event ID (an older build, or a local
        // echo not yet sent) can't reach its original after a reload; keep
        // the text and send it as a plain message instead.
        reply: reply == null || reply["eid"] == null ? null : _eventFrom(reply),
      );
    }
    return (text: "", reply: null);
  }

  void write(String room, String text, Event? reply) {
    final key = _key(room);
    if (text.isEmpty && reply == null) {
      if (prefs?.containsKey(key) ?? false) unawaited(prefs?.remove(key));
    } else {
      unawaited(
        prefs?.setString(
          key,
          jsonEncode({
            "text": text,
            "reply": reply == null ? null : _event(reply),
          }),
        ),
      );
    }
  }
}

@riverpod
AsyncValue<IList<Event>> mergedConversation(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final person = ref
      .watch(contactsProvider(session))
      .where((p) => p.id == personId)
      .firstOrNull;
  if (person == null) return const AsyncData(IListConst([]));
  final parts = [
    for (final r in person.routes)
      ref.watch(timelineProvider(session, r.roomId)),
  ];
  final loaded = parts.where((p) => p.hasValue);
  if (loaded.isEmpty && parts.isNotEmpty) return parts.first;
  return AsyncData(
    // byTime returns a fresh list or an already unmodifiable view.
    byTime([for (final p in loaded) p.requireValue.unlockView]).lockUnsafe,
  );
}

/// Sends, keyed by (session, room): each route shows its own pending or
/// failed state, and only an explicit submit calls the core.
final sendMessage = Mutation<void>();

/// Edits, keyed by (session, room, item).
final editMessage = Mutation<void>();

/// Returns false while the same route already has a send in flight, or when
/// the core rejects it; the mutation state carries the error for the UI.
Future<bool> submitText(
  MutationTarget target,
  LoomSession session,
  String roomId,
  String body,
) async {
  final mutation = sendMessage((session, roomId));
  if (target.container.read(mutation) is MutationPending) return false;
  try {
    await mutation.run(
      target,
      (_) => session.sendText(roomId: roomId, body: body),
    );
    return true;
  } on Object {
    return false;
  }
}

Future<bool> submitEdit(
  MutationTarget target,
  LoomSession session,
  Event e,
  String body,
) async {
  try {
    await editMessage((session, e.roomId, e.id)).run(
      target,
      (_) => session.edit(roomId: e.roomId, itemId: e.id, body: body),
    );
    return true;
  } on Object {
    return false;
  }
}
