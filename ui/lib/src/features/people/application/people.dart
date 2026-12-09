import "dart:async";

import "package:collection/collection.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/experimental/persist.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../providers.dart";
import "../../../../style.dart";

part "people.g.dart";

extension PeopleBookOf on Ref {
  PeopleBook peopleBookOf(LoomSession session) {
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
        options: offlineCache,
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
    ref.peopleBookOf(session)
        .directory(ref.watch(roomListProvider(session)).value?.unlock ?? [])
        .lock;
