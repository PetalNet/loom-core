// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'people.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Photos shared with a person, by asset ID with their labels, or null when
/// the client has no media history to show (the live client today). The
/// offline preview overrides it.

@ProviderFor(sharedPhotos)
final sharedPhotosProvider = SharedPhotosFamily._();

/// Photos shared with a person, by asset ID with their labels, or null when
/// the client has no media history to show (the live client today). The
/// offline preview overrides it.

final class SharedPhotosProvider
    extends
        $FunctionalProvider<
          Map<String, String>?,
          Map<String, String>?,
          Map<String, String>?
        >
    with $Provider<Map<String, String>?> {
  /// Photos shared with a person, by asset ID with their labels, or null when
  /// the client has no media history to show (the live client today). The
  /// offline preview overrides it.
  SharedPhotosProvider._({
    required SharedPhotosFamily super.from,
    required String super.argument,
  }) : super(
         retry: null,
         name: r'sharedPhotosProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$sharedPhotosHash();

  @override
  String toString() {
    return r'sharedPhotosProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $ProviderElement<Map<String, String>?> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  Map<String, String>? create(Ref ref) {
    final argument = this.argument as String;
    return sharedPhotos(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, String>? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, String>?>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is SharedPhotosProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$sharedPhotosHash() => r'2346436cbc2f7b392f0018c6382670e26e36fd20';

/// Photos shared with a person, by asset ID with their labels, or null when
/// the client has no media history to show (the live client today). The
/// offline preview overrides it.

final class SharedPhotosFamily extends $Family
    with $FunctionalFamilyOverride<Map<String, String>?, String> {
  SharedPhotosFamily._()
    : super(
        retry: null,
        name: r'sharedPhotosProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Photos shared with a person, by asset ID with their labels, or null when
  /// the client has no media history to show (the live client today). The
  /// offline preview overrides it.

  SharedPhotosProvider call(String personId) =>
      SharedPhotosProvider._(argument: personId, from: this);

  @override
  String toString() => r'sharedPhotosProvider';
}

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Petra", never the SDK's computed "petra
/// and 2 others" that counts bridge bots. Null until the room list has it.

@ProviderFor(roomName)
final roomNameProvider = RoomNameFamily._();

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Petra", never the SDK's computed "petra
/// and 2 others" that counts bridge bots. Null until the room list has it.

final class RoomNameProvider
    extends $FunctionalProvider<String?, String?, String?>
    with $Provider<String?> {
  /// A room's name everywhere Loom shows one (inbox row, chat header,
  /// notification title): the name of the person or chat the inbox lists it
  /// under, so a bridged DM reads "Petra", never the SDK's computed "petra
  /// and 2 others" that counts bridge bots. Null until the room list has it.
  RoomNameProvider._({
    required RoomNameFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'roomNameProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$roomNameHash();

  @override
  String toString() {
    return r'roomNameProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<String?> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  String? create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return roomName(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(String? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<String?>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is RoomNameProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$roomNameHash() => r'ebe8c3c4baeaaab709595ee3103efef64cf05526';

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Petra", never the SDK's computed "petra
/// and 2 others" that counts bridge bots. Null until the room list has it.

final class RoomNameFamily extends $Family
    with $FunctionalFamilyOverride<String?, (LoomSession, String)> {
  RoomNameFamily._()
    : super(
        retry: null,
        name: r'roomNameProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// A room's name everywhere Loom shows one (inbox row, chat header,
  /// notification title): the name of the person or chat the inbox lists it
  /// under, so a bridged DM reads "Petra", never the SDK's computed "petra
  /// and 2 others" that counts bridge bots. Null until the room list has it.

  RoomNameProvider call(LoomSession session, String roomId) =>
      RoomNameProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'roomNameProvider';
}

/// Everyone with a chat, once the room list is there to say who has one.

@ProviderFor(contacts)
final contactsProvider = ContactsFamily._();

/// Everyone with a chat, once the room list is there to say who has one.

final class ContactsProvider
    extends
        $FunctionalProvider<
          AsyncValue<IList<Contact>>,
          AsyncValue<IList<Contact>>,
          AsyncValue<IList<Contact>>
        >
    with $Provider<AsyncValue<IList<Contact>>> {
  /// Everyone with a chat, once the room list is there to say who has one.
  ContactsProvider._({
    required ContactsFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: null,
         name: r'contactsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$contactsHash();

  @override
  String toString() {
    return r'contactsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $ProviderElement<AsyncValue<IList<Contact>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<IList<Contact>> create(Ref ref) {
    final argument = this.argument as LoomSession;
    return contacts(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<IList<Contact>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<IList<Contact>>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ContactsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$contactsHash() => r'a205511e820a2cd82f4092b4f3cd0a9ccf115138';

/// Everyone with a chat, once the room list is there to say who has one.

final class ContactsFamily extends $Family
    with $FunctionalFamilyOverride<AsyncValue<IList<Contact>>, LoomSession> {
  ContactsFamily._()
    : super(
        retry: null,
        name: r'contactsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Everyone with a chat, once the room list is there to say who has one.

  ContactsProvider call(LoomSession session) =>
      ContactsProvider._(argument: session, from: this);

  @override
  String toString() => r'contactsProvider';
}
