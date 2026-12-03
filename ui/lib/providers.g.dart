// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(deviceSettings)
final deviceSettingsProvider = DeviceSettingsProvider._();

final class DeviceSettingsProvider
    extends
        $FunctionalProvider<
          SharedPreferences?,
          SharedPreferences?,
          SharedPreferences?
        >
    with $Provider<SharedPreferences?> {
  DeviceSettingsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'deviceSettingsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$deviceSettingsHash();

  @$internal
  @override
  $ProviderElement<SharedPreferences?> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  SharedPreferences? create(Ref ref) {
    return deviceSettings(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(SharedPreferences? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<SharedPreferences?>(value),
    );
  }
}

String _$deviceSettingsHash() => r'35dd8076d2689f7a17a9f860f0b55ce3782c2655';

@ProviderFor(NetworkOptions)
final networkOptionsProvider = NetworkOptionsFamily._();

final class NetworkOptionsProvider
    extends $NotifierProvider<NetworkOptions, Set<NetworkOption>> {
  NetworkOptionsProvider._({
    required NetworkOptionsFamily super.from,
    required Network super.argument,
  }) : super(
         retry: null,
         name: r'networkOptionsProvider',
         isAutoDispose: false,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$networkOptionsHash();

  @override
  String toString() {
    return r'networkOptionsProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  NetworkOptions create() => NetworkOptions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Set<NetworkOption> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Set<NetworkOption>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is NetworkOptionsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$networkOptionsHash() => r'0f490fdd67cb6a8d9fa655b905c39c8d595afc2d';

final class NetworkOptionsFamily extends $Family
    with
        $ClassFamilyOverride<
          NetworkOptions,
          Set<NetworkOption>,
          Set<NetworkOption>,
          Set<NetworkOption>,
          Network
        > {
  NetworkOptionsFamily._()
    : super(
        retry: null,
        name: r'networkOptionsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: false,
      );

  NetworkOptionsProvider call(Network network) =>
      NetworkOptionsProvider._(argument: network, from: this);

  @override
  String toString() => r'networkOptionsProvider';
}

abstract class _$NetworkOptions extends $Notifier<Set<NetworkOption>> {
  late final _$args = ref.$arg as Network;
  Network get network => _$args;

  Set<NetworkOption> build(Network network);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Set<NetworkOption>, Set<NetworkOption>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Set<NetworkOption>, Set<NetworkOption>>,
              Set<NetworkOption>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}

@ProviderFor(Account)
final accountProvider = AccountProvider._();

final class AccountProvider
    extends $AsyncNotifierProvider<Account, LoomSession?> {
  AccountProvider._()
    : super(
        from: null,
        argument: null,
        retry: noRetry,
        name: r'accountProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$accountHash();

  @$internal
  @override
  Account create() => Account();
}

String _$accountHash() => r'aa43dac5275bcb0f1b34866735f8eef92225f827';

abstract class _$Account extends $AsyncNotifier<LoomSession?> {
  FutureOr<LoomSession?> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<LoomSession?>, LoomSession?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<LoomSession?>, LoomSession?>,
              AsyncValue<LoomSession?>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(Preferences)
final preferencesProvider = PreferencesProvider._();

final class PreferencesProvider
    extends $NotifierProvider<Preferences, ({bool haptics, bool night})> {
  PreferencesProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'preferencesProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$preferencesHash();

  @$internal
  @override
  Preferences create() => Preferences();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(({bool haptics, bool night}) value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<({bool haptics, bool night})>(value),
    );
  }
}

String _$preferencesHash() => r'16003a2599b6d07c00cc17d8bc32b364d2c07525';

abstract class _$Preferences extends $Notifier<({bool haptics, bool night})> {
  ({bool haptics, bool night}) build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<({bool haptics, bool night}), ({bool haptics, bool night})>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                ({bool haptics, bool night}),
                ({bool haptics, bool night})
              >,
              ({bool haptics, bool night}),
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(syncStatus)
final syncStatusProvider = SyncStatusFamily._();

final class SyncStatusProvider
    extends $FunctionalProvider<AsyncValue<String>, String, Stream<String>>
    with $FutureModifier<String>, $StreamProvider<String> {
  SyncStatusProvider._({
    required SyncStatusFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: noRetry,
         name: r'syncStatusProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$syncStatusHash();

  @override
  String toString() {
    return r'syncStatusProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<String> $createElement($ProviderPointer pointer) =>
      $StreamProviderElement(pointer);

  @override
  Stream<String> create(Ref ref) {
    final argument = this.argument as LoomSession;
    return syncStatus(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is SyncStatusProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$syncStatusHash() => r'b21b18000564668db7058bd275c8133dceb1d80b';

final class SyncStatusFamily extends $Family
    with $FunctionalFamilyOverride<Stream<String>, LoomSession> {
  SyncStatusFamily._()
    : super(
        retry: noRetry,
        name: r'syncStatusProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  SyncStatusProvider call(LoomSession session) =>
      SyncStatusProvider._(argument: session, from: this);

  @override
  String toString() => r'syncStatusProvider';
}

@ProviderFor(roomList)
final roomListProvider = RoomListFamily._();

final class RoomListProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<RoomSummary>>,
          List<RoomSummary>,
          Stream<List<RoomSummary>>
        >
    with
        $FutureModifier<List<RoomSummary>>,
        $StreamProvider<List<RoomSummary>> {
  RoomListProvider._({
    required RoomListFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: noRetry,
         name: r'roomListProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$roomListHash();

  @override
  String toString() {
    return r'roomListProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $StreamProviderElement<List<RoomSummary>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<RoomSummary>> create(Ref ref) {
    final argument = this.argument as LoomSession;
    return roomList(ref, argument);
  }

  @override
  bool operator ==(Object other) {
    return other is RoomListProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$roomListHash() => r'bba576309ce381f3e37760c5ee064bd69dbcb9f5';

final class RoomListFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<RoomSummary>>, LoomSession> {
  RoomListFamily._()
    : super(
        retry: noRetry,
        name: r'roomListProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  RoomListProvider call(LoomSession session) =>
      RoomListProvider._(argument: session, from: this);

  @override
  String toString() => r'roomListProvider';
}

@ProviderFor(inboxRows)
final inboxRowsProvider = InboxRowsFamily._();

final class InboxRowsProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<ThreadRow>>,
          AsyncValue<List<ThreadRow>>,
          AsyncValue<List<ThreadRow>>
        >
    with $Provider<AsyncValue<List<ThreadRow>>> {
  InboxRowsProvider._({
    required InboxRowsFamily super.from,
    required (LoomSession, {bool all}) super.argument,
  }) : super(
         retry: null,
         name: r'inboxRowsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$inboxRowsHash();

  @override
  String toString() {
    return r'inboxRowsProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<AsyncValue<List<ThreadRow>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<List<ThreadRow>> create(Ref ref) {
    final argument = this.argument as (LoomSession, {bool all});
    return inboxRows(ref, argument.$1, all: argument.all);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<List<ThreadRow>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<List<ThreadRow>>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is InboxRowsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$inboxRowsHash() => r'ae76de4f7f225a2452719c985eecc3067ae1290a';

final class InboxRowsFamily extends $Family
    with
        $FunctionalFamilyOverride<
          AsyncValue<List<ThreadRow>>,
          (LoomSession, {bool all})
        > {
  InboxRowsFamily._()
    : super(
        retry: null,
        name: r'inboxRowsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  InboxRowsProvider call(LoomSession session, {bool all = false}) =>
      InboxRowsProvider._(argument: (session, all: all), from: this);

  @override
  String toString() => r'inboxRowsProvider';
}

@ProviderFor(contacts)
final contactsProvider = ContactsFamily._();

final class ContactsProvider
    extends $FunctionalProvider<List<Contact>, List<Contact>, List<Contact>>
    with $Provider<List<Contact>> {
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
  $ProviderElement<List<Contact>> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  List<Contact> create(Ref ref) {
    final argument = this.argument as LoomSession;
    return contacts(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(List<Contact> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<List<Contact>>(value),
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

String _$contactsHash() => r'8038e69fc773223a696269485e296edd0dc44a62';

final class ContactsFamily extends $Family
    with $FunctionalFamilyOverride<List<Contact>, LoomSession> {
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

@ProviderFor(timeline)
final timelineProvider = TimelineFamily._();

final class TimelineProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<Event>>,
          List<Event>,
          Stream<List<Event>>
        >
    with $FutureModifier<List<Event>>, $StreamProvider<List<Event>> {
  TimelineProvider._({
    required TimelineFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: noRetry,
         name: r'timelineProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$timelineHash();

  @override
  String toString() {
    return r'timelineProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $StreamProviderElement<List<Event>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<Event>> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return timeline(ref, argument.$1, argument.$2);
  }

  @override
  bool operator ==(Object other) {
    return other is TimelineProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineHash() => r'94a74612393e391bed94649b954a9c8e8f208a78';

final class TimelineFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<Event>>, (LoomSession, String)> {
  TimelineFamily._()
    : super(
        retry: noRetry,
        name: r'timelineProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  TimelineProvider call(LoomSession session, String roomId) =>
      TimelineProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'timelineProvider';
}

@ProviderFor(mergedConversation)
final mergedConversationProvider = MergedConversationFamily._();

final class MergedConversationProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<Event>>,
          AsyncValue<List<Event>>,
          AsyncValue<List<Event>>
        >
    with $Provider<AsyncValue<List<Event>>> {
  MergedConversationProvider._({
    required MergedConversationFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'mergedConversationProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$mergedConversationHash();

  @override
  String toString() {
    return r'mergedConversationProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<AsyncValue<List<Event>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<List<Event>> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return mergedConversation(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<List<Event>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<List<Event>>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MergedConversationProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$mergedConversationHash() =>
    r'2b8f90ec6f4d4df17ab6ecd502a4a3313d267534';

final class MergedConversationFamily extends $Family
    with
        $FunctionalFamilyOverride<
          AsyncValue<List<Event>>,
          (LoomSession, String)
        > {
  MergedConversationFamily._()
    : super(
        retry: null,
        name: r'mergedConversationProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  MergedConversationProvider call(LoomSession session, String personId) =>
      MergedConversationProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'mergedConversationProvider';
}

@ProviderFor(Send)
final sendProvider = SendFamily._();

final class SendProvider extends $NotifierProvider<Send, AsyncValue<void>> {
  SendProvider._({
    required SendFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'sendProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$sendHash();

  @override
  String toString() {
    return r'sendProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  Send create() => Send();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<void> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<void>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is SendProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$sendHash() => r'9dcaa9df77e87fd87c1dbf8a3e6a9bb99d3414e2';

final class SendFamily extends $Family
    with
        $ClassFamilyOverride<
          Send,
          AsyncValue<void>,
          AsyncValue<void>,
          AsyncValue<void>,
          (LoomSession, String)
        > {
  SendFamily._()
    : super(
        retry: null,
        name: r'sendProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  SendProvider call(LoomSession session, String roomId) =>
      SendProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'sendProvider';
}

abstract class _$Send extends $Notifier<AsyncValue<void>> {
  late final _$args = ref.$arg as (LoomSession, String);
  LoomSession get session => _$args.$1;
  String get roomId => _$args.$2;

  AsyncValue<void> build(LoomSession session, String roomId);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<void>, AsyncValue<void>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<void>, AsyncValue<void>>,
              AsyncValue<void>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}
