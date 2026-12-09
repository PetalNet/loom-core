// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'people.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The people the inbox starts from before manual links. The live client
/// has no address book, so people come from its rooms; the offline preview
/// overrides this with its fixture book.

@ProviderFor(peopleSource)
final peopleSourceProvider = PeopleSourceProvider._();

/// The people the inbox starts from before manual links. The live client
/// has no address book, so people come from its rooms; the offline preview
/// overrides this with its fixture book.

final class PeopleSourceProvider
    extends $FunctionalProvider<PeopleBook, PeopleBook, PeopleBook>
    with $Provider<PeopleBook> {
  /// The people the inbox starts from before manual links. The live client
  /// has no address book, so people come from its rooms; the offline preview
  /// overrides this with its fixture book.
  PeopleSourceProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'peopleSourceProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$peopleSourceHash();

  @$internal
  @override
  $ProviderElement<PeopleBook> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  PeopleBook create(Ref ref) {
    return peopleSource(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(PeopleBook value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<PeopleBook>(value),
    );
  }
}

String _$peopleSourceHash() => r'cb899ff5e20e872f735e7ba31c649a6b6b6ebcd9';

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

/// Contacts combined or split by hand (#111), cached so the inbox paints
/// them merged before the account data loads.

@ProviderFor(ManualPeople)
final manualPeopleProvider = ManualPeopleFamily._();

/// Contacts combined or split by hand (#111), cached so the inbox paints
/// them merged before the account data loads.
final class ManualPeopleProvider
    extends $AsyncNotifierProvider<ManualPeople, PeopleLinks> {
  /// Contacts combined or split by hand (#111), cached so the inbox paints
  /// them merged before the account data loads.
  ManualPeopleProvider._({
    required ManualPeopleFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: noRetry,
         name: r'manualPeopleProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$manualPeopleHash();

  @override
  String toString() {
    return r'manualPeopleProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  ManualPeople create() => ManualPeople();

  @override
  bool operator ==(Object other) {
    return other is ManualPeopleProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$manualPeopleHash() => r'e16cd5ea7889b243ab67f8d6165eafff5a9a401c';

/// Contacts combined or split by hand (#111), cached so the inbox paints
/// them merged before the account data loads.

final class ManualPeopleFamily extends $Family
    with
        $ClassFamilyOverride<
          ManualPeople,
          AsyncValue<PeopleLinks>,
          PeopleLinks,
          FutureOr<PeopleLinks>,
          LoomSession
        > {
  ManualPeopleFamily._()
    : super(
        retry: noRetry,
        name: r'manualPeopleProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Contacts combined or split by hand (#111), cached so the inbox paints
  /// them merged before the account data loads.

  ManualPeopleProvider call(LoomSession session) =>
      ManualPeopleProvider._(argument: session, from: this);

  @override
  String toString() => r'manualPeopleProvider';
}

/// Contacts combined or split by hand (#111), cached so the inbox paints
/// them merged before the account data loads.

abstract class _$ManualPeople extends $AsyncNotifier<PeopleLinks> {
  late final _$args = ref.$arg as LoomSession;
  LoomSession get session => _$args;

  FutureOr<PeopleLinks> build(LoomSession session);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<PeopleLinks>, PeopleLinks>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<PeopleLinks>, PeopleLinks>,
              AsyncValue<PeopleLinks>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Parker", never the SDK's computed "parker
/// and 2 others" that counts bridge bots. Null until the room list has it.

@ProviderFor(roomName)
final roomNameProvider = RoomNameFamily._();

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Parker", never the SDK's computed "parker
/// and 2 others" that counts bridge bots. Null until the room list has it.

final class RoomNameProvider
    extends $FunctionalProvider<String?, String?, String?>
    with $Provider<String?> {
  /// A room's name everywhere Loom shows one (inbox row, chat header,
  /// notification title): the name of the person or chat the inbox lists it
  /// under, so a bridged DM reads "Parker", never the SDK's computed "parker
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

String _$roomNameHash() => r'311269dc547d5a2ce41bd568bd681076b15b48ea';

/// A room's name everywhere Loom shows one (inbox row, chat header,
/// notification title): the name of the person or chat the inbox lists it
/// under, so a bridged DM reads "Parker", never the SDK's computed "parker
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
  /// under, so a bridged DM reads "Parker", never the SDK's computed "parker
  /// and 2 others" that counts bridge bots. Null until the room list has it.

  RoomNameProvider call(LoomSession session, String roomId) =>
      RoomNameProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'roomNameProvider';
}

@ProviderFor(contacts)
final contactsProvider = ContactsFamily._();

final class ContactsProvider
    extends $FunctionalProvider<IList<Contact>, IList<Contact>, IList<Contact>>
    with $Provider<IList<Contact>> {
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
  $ProviderElement<IList<Contact>> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  IList<Contact> create(Ref ref) {
    final argument = this.argument as LoomSession;
    return contacts(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(IList<Contact> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<IList<Contact>>(value),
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

String _$contactsHash() => r'2d3dc916030cf3b607c89bb3f64ba36644b1757f';

final class ContactsFamily extends $Family
    with $FunctionalFamilyOverride<IList<Contact>, LoomSession> {
  ContactsFamily._()
    : super(
        retry: null,
        name: r'contactsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  ContactsProvider call(LoomSession session) =>
      ContactsProvider._(argument: session, from: this);

  @override
  String toString() => r'contactsProvider';
}
