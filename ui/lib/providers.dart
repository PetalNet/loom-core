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
import "src/features/session/application/account.dart";
import "src/features/session/application/sync.dart";
import "src/shared/http.dart";
import "src/shared/provider_utils.dart";
import "src/shared/storage.dart";

export "src/features/session/application/account.dart";
export "src/features/session/application/sync.dart";
export "src/shared/clock.dart";
export "src/shared/http.dart";
export "src/shared/provider_utils.dart";
export "src/shared/storage.dart";

part "providers.g.dart";

enum NetworkOption { inAll, icon, colour, notifications, servers }

@Riverpod(keepAlive: true)
class NetworkOptions extends _$NetworkOptions {
  late String _prefix;
  @override
  ISet<NetworkOption> build(Network network) {
    final user = ref.watch(accountProvider).value?.userId();
    _prefix = "network.$user.${network.name}";
    final store = ref.watch(deviceSettingsProvider);
    return {
      for (final option in NetworkOption.values)
        if (store?.getBool("$_prefix.${option.name}") ??
            (option != NetworkOption.servers))
          option,
    }.lock;
  }

  Future<void> change(NetworkOption option, {required bool enabled}) async {
    state = enabled ? state.add(option) : state.remove(option);
    await ref
        .read(deviceSettingsProvider)
        ?.setBool("$_prefix.${option.name}", enabled);
  }
}

@Riverpod(keepAlive: true)
class Preferences extends _$Preferences {
  @override
  ({bool night, bool haptics}) build() => (night: true, haptics: true);
  void themeMode({required bool night}) =>
      state = (night: night, haptics: state.haptics);
  void tactile({required bool haptics}) =>
      state = (night: state.night, haptics: haptics);
  void tick() {
    if (state.haptics) unawaited(HapticFeedback.selectionClick());
  }
}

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

/// The conversation open in the detail pane on wide windows. Narrow windows
/// push routes instead and leave this empty.
typedef Selection = ({String personId, String? roomId});

@Riverpod(keepAlive: true)
class SelectedChat extends _$SelectedChat {
  @override
  Selection? build() {
    ref.watch(accountProvider);
    return null;
  }

  // A command, not a property: callers read the provider, not the notifier.
  // ignore: use_setters_to_change_properties
  void open(Selection? s) => state = s;
}

extension on Ref {
  PeopleBook peopleBook(LoomSession session) {
    final b = watch(peopleSourceProvider);
    return PeopleBook(
      b.contacts,
      b.pins,
      b.folders,
      fromRooms: b.fromRooms,
      links: watch(manualPeopleProvider(session)).value ?? noLinks,
    );
  }
}

/// How long media and link previews stay after they leave the screen.
const _offScreen = Duration(seconds: 30);

/// At most 8 media downloads at once; the rest wait their turn, and a row
/// scrolled away before its turn never asks at all.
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
  if (pool.running >= 8) {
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

const _cache = StorageOptions(cacheTime: StorageCacheTime(Duration(days: 14)));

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
        options: _cache,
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

/// The people the inbox starts from before manual links. The live client
/// has no address book, so people come from its rooms; the offline preview
/// overrides this with its fixture book.
@riverpod
PeopleBook peopleSource(Ref ref) => PeopleBook([], {}, {}, fromRooms: true);

/// Photos shared with a person, by asset ID with their labels, or null when
/// the client has no media history to show (the live client today). The
/// offline preview overrides it.
@riverpod
Map<String, String>? sharedPhotos(Ref ref, String personId) => null;

/// Contacts combined or split by hand (#111), cached so the inbox paints
/// them merged before the account data loads.
@Riverpod(retry: noRetry)
class ManualPeople extends _$ManualPeople {
  @override
  Future<PeopleLinks> build(LoomSession session) async {
    ref.retainSession(session);
    if (ref.watch(cacheStorageProvider) case final storage?) {
      persist(
        storage,
        key: "people.${session.userId()}",
        options: _cache,
        encode: encodeLinks,
        decode: parseLinks,
      );
    }
    return parseLinks(await session.peopleLinks());
  }

  /// Shows [a] and [b] as one person on every device of this account.
  Future<void> combine(Contact a, Contact b) => _save(
    combineRooms(state.value ?? noLinks, {
      for (final p in [a, b])
        for (final r in p.routes) r.roomId,
    }),
  );

  /// Shows each of [p]'s chats on its own again.
  Future<void> split(Contact p) => _save(
    splitRooms(state.value ?? noLinks, {for (final r in p.routes) r.roomId}),
  );

  Future<void> _save(PeopleLinks next) async {
    final before = state;
    state = AsyncData(next);
    try {
      await session.setPeopleLinks(encodeLinks(next));
    } on Object {
      state = before;
      rethrow;
    }
  }
}

@riverpod
AsyncValue<IList<ThreadRow>> inboxRows(
  Ref ref,
  LoomSession session, {
  bool all = false,
}) {
  final rooms = ref.watch(roomListProvider(session));
  if (!rooms.hasValue) {
    final status = ref.watch(syncStatusProvider(session));
    if (status.hasError ||
        status.value == "terminated" ||
        (status.value?.startsWith("error:") ?? false)) {
      return AsyncError(
        status.error ?? StateError(status.requireValue),
        status.stackTrace ?? StackTrace.current,
      );
    }
  }
  final hidden = {
    if (all)
      for (final n in Network.values)
        if (!ref.watch(networkOptionsProvider(n)).contains(NetworkOption.inAll))
          n,
  };
  final book = ref.peopleBook(session);
  IList<ThreadRow> rows(IList<RoomSummary> rs) {
    var list = rs.unlock;
    if (hidden.isNotEmpty) {
      final excluded = {
        for (final p in book.directory(list))
          for (final r in p.routes)
            if (hidden.contains(r.network)) r.roomId,
      };
      list = list.where((r) => !excluded.contains(r.id)).toList();
    }
    return book.inbox(session.userId(), list).lock;
  }

  // Riverpod restores a persisted stream as AsyncLoading with a cached value.
  // whenData alone drops that value until the first live snapshot arrives.
  if (rooms.value case final cached?) return AsyncData(rows(cached));
  return rooms.whenData(rows);
}

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Parker", never the SDK's computed "parker
/// and 2 others" that counts bridge bots. Null until the room list has it.
@riverpod
String? roomName(Ref ref, LoomSession session, String roomId) => ref
    .watch(contactsProvider(session))
    .where((c) => c.routes.any((r) => r.roomId == roomId))
    .firstOrNull
    ?.name;

@riverpod
IList<Contact> contacts(Ref ref, LoomSession session) =>
    ref.peopleBook(session)
        .directory(ref.watch(roomListProvider(session)).value?.unlock ?? [])
        .lock;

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
        options: _cache,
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
