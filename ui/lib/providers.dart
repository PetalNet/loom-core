import 'dart:async';

import 'package:flutter/services.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'live.dart';
import 'loom.dart';
import 'mock.dart';

part 'providers.g.dart';

Duration? noRetry(int _, Object _) => null;

@Riverpod(keepAlive: true)
SharedPreferences? deviceSettings(Ref ref) => null;

enum NetworkOption { inAll, icon, colour, notifications, servers }

@Riverpod(keepAlive: true)
class NetworkOptions extends _$NetworkOptions {
  late String _prefix;
  @override
  Set<NetworkOption> build(Network network) {
    final user = ref.watch(accountProvider).value?.userId();
    _prefix = 'network.$user.${network.name}';
    final store = ref.watch(deviceSettingsProvider);
    return {
      for (final option in NetworkOption.values)
        if (store?.getBool('$_prefix.${option.name}') ??
            (option != NetworkOption.servers))
          option,
    };
  }

  Future<void> change(NetworkOption option, bool enabled) async {
    final next = {...state};
    if (enabled) {
      next.add(option);
    } else {
      next.remove(option);
    }
    state = next;
    await ref
        .read(deviceSettingsProvider)
        ?.setBool('$_prefix.${option.name}', enabled);
  }
}

@Riverpod(keepAlive: true, retry: noRetry)
class Account extends _$Account {
  final _leases = <void Function()>{};
  @override
  Future<LoomSession?> build() => LiveSession.restore();

  void replace(LoomSession next) {
    if (identical(next, state.value)) return;
    for (final close in _leases.toList()) {
      close();
    }
    _leases.clear();
    state = AsyncData(next);
  }

  void preview() => replace(MockLoom());
}

@Riverpod(keepAlive: true)
class Preferences extends _$Preferences {
  @override
  ({bool night, bool haptics}) build() => (night: true, haptics: true);
  void themeMode(bool v) => state = (night: v, haptics: state.haptics);
  void tactile(bool v) => state = (night: state.night, haptics: v);
  void tick() {
    if (state.haptics) HapticFeedback.selectionClick();
  }
}

// Navigation must not restart a native stream: FRB cancellation does not yet
// stop the Rust listener. Release the Dart cache when this account is replaced.
void _retainSession(Ref ref, LoomSession session) {
  if (!identical(ref.read(accountProvider).value, session)) return;
  final leases = ref.read(accountProvider.notifier)._leases;
  final close = ref.keepAlive().close;
  leases.add(close);
  ref.onDispose(() => leases.remove(close));
}

@Riverpod(retry: noRetry)
Stream<String> syncStatus(Ref ref, LoomSession session) {
  _retainSession(ref, session);
  return session.startSync();
}

@Riverpod(retry: noRetry)
Stream<List<RoomSummary>> roomList(Ref ref, LoomSession session) {
  _retainSession(ref, session);
  final ready = Completer<void>();
  ref.listen(syncStatusProvider(session), (_, status) {
    if (ready.isCompleted) return;
    if (status.value == 'running') ready.complete();
  }, fireImmediately: true);
  return Stream.fromFuture(ready.future).asyncExpand(
    (_) => ref.mounted
        ? applyEdits(snapshots(session.rooms()))
        : const Stream.empty(),
  );
}

PeopleBook _book(LoomSession session) => session is MockLoom
    ? session.book
    : PeopleBook([], {}, {}, fromRooms: true);

@riverpod
AsyncValue<List<ThreadRow>> inboxRows(
  Ref ref,
  LoomSession session, {
  bool all = false,
}) {
  final rooms = ref.watch(roomListProvider(session));
  if (!rooms.hasValue) {
    final status = ref.watch(syncStatusProvider(session));
    if (status.hasError ||
        status.value == 'terminated' ||
        (status.value?.startsWith('error:') ?? false)) {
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
  final book = _book(session);
  return rooms.whenData((rs) {
    if (hidden.isNotEmpty) {
      final excluded = {
        for (final p in book.directory(rs))
          for (final r in p.routes)
            if (hidden.contains(r.network)) r.roomId,
      };
      rs = rs.where((r) => !excluded.contains(r.id)).toList();
    }
    return book.inbox(session.userId(), rs);
  });
}

@riverpod
List<Contact> contacts(Ref ref, LoomSession session) =>
    _book(session).directory(ref.watch(roomListProvider(session)).value ?? []);

@Riverpod(retry: noRetry)
Stream<List<Event>> timeline(Ref ref, LoomSession session, String roomId) {
  _retainSession(ref, session);
  final me = session.userId();
  return applyEdits(snapshots(session.timeline(roomId: roomId)))
      .map((entries) => roomEvents(me, roomId, entries));
}

@riverpod
AsyncValue<List<Event>> mergedConversation(
  Ref ref,
  LoomSession session,
  String personId,
) {
  final person = ref
      .watch(contactsProvider(session))
      .where((p) => p.id == personId)
      .firstOrNull;
  if (person == null) return const AsyncData([]);
  final parts = [
    for (final r in person.routes)
      ref.watch(timelineProvider(session, r.roomId)),
  ];
  for (final part in parts) {
    if (part.hasError || !part.hasValue) return part;
  }
  return AsyncData(
    parts.expand((p) => p.requireValue).toList()
      ..sort((a, b) => a.time.compareTo(b.time)),
  );
}

@riverpod
class Send extends _$Send {
  @override
  AsyncValue<void> build(LoomSession session, String roomId) =>
      const AsyncData(null);

  Future<bool> submit(String body) async {
    if (state.isLoading) return false;
    final pending = ref.keepAlive();
    state = const AsyncLoading();
    try {
      await session.sendText(roomId: roomId, body: body);
      if (ref.mounted) state = const AsyncData(null);
      return true;
    } catch (e, st) {
      if (ref.mounted) state = AsyncError(e, st);
      return false;
    } finally {
      pending.close();
    }
  }
}
