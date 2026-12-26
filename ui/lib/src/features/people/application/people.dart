import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:hooks_riverpod/hooks_riverpod.dart"
    show ProviderListenableSelect;
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../networks/registry.dart";
import "../../session/domain/session.dart";
import "../domain/people_book.dart";
import "address_book.dart";
import "people.dart";

part "people.g.dart";

extension PeopleBookOf on Ref {
  PeopleBook peopleBookOf(LoomSession session) {
    final AddressBook book = watch(addressBookProvider(session));
    return PeopleBook(book.cards, book.pinIds.toSet());
  }
}

/// Photos shared with a person, by asset ID with their labels, or null when
/// the client has no media history to show (the live client today). The
/// offline preview overrides it.
@riverpod
Map<String, String>? sharedPhotos(Ref ref, String personId) => null;

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Petra", never the SDK's computed "petra
/// and 2 others" that counts bridge bots. Null until the room list has it.
@riverpod
String? roomName(Ref ref, LoomSession session, String roomId) =>
    ref.watch(addressBookProvider(session).select((b) => b.names[roomId]));

/// Everyone with a chat, once the room list is there to say who has one.
@riverpod
AsyncValue<IList<Contact>> contacts(Ref ref, LoomSession session) {
  final PeopleBook book = ref.peopleBookOf(session);
  return ref
      .watch(unifiedRoomsProvider(session))
      .derive((rooms) => book.directory(rooms.unlock).lock);
}
