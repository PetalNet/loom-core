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

/// Null when no device settings are injected (tests): nothing is persisted.

@ProviderFor(cacheStorage)
final cacheStorageProvider = CacheStorageProvider._();

/// Null when no device settings are injected (tests): nothing is persisted.

final class CacheStorageProvider
    extends
        $FunctionalProvider<
          Storage<String, String>?,
          Storage<String, String>?,
          Storage<String, String>?
        >
    with $Provider<Storage<String, String>?> {
  /// Null when no device settings are injected (tests): nothing is persisted.
  CacheStorageProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'cacheStorageProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$cacheStorageHash();

  @$internal
  @override
  $ProviderElement<Storage<String, String>?> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  Storage<String, String>? create(Ref ref) {
    return cacheStorage(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Storage<String, String>? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Storage<String, String>?>(value),
    );
  }
}

String _$cacheStorageHash() => r'90d20939c2f099f6867f2769aaba28c71e5eb55c';

@ProviderFor(NetworkOptions)
final networkOptionsProvider = NetworkOptionsFamily._();

final class NetworkOptionsProvider
    extends $NotifierProvider<NetworkOptions, ISet<NetworkOption>> {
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
  Override overrideWithValue(ISet<NetworkOption> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ISet<NetworkOption>>(value),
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

String _$networkOptionsHash() => r'dff0dd5662838b8785575f18b3573083a5501130';

final class NetworkOptionsFamily extends $Family
    with
        $ClassFamilyOverride<
          NetworkOptions,
          ISet<NetworkOption>,
          ISet<NetworkOption>,
          ISet<NetworkOption>,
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

abstract class _$NetworkOptions extends $Notifier<ISet<NetworkOption>> {
  late final _$args = ref.$arg as Network;
  Network get network => _$args;

  ISet<NetworkOption> build(Network network);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ISet<NetworkOption>, ISet<NetworkOption>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ISet<NetworkOption>, ISet<NetworkOption>>,
              ISet<NetworkOption>,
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

String _$accountHash() => r'51f64bbe9a039c6a0503b3ef4a5692bd829f59d9';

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

/// Whether the app runs the offline preview: the fixture account with every
/// network to explore. Only `previewOverrides` sets it; screens read it to
/// label the preview, never to ask what kind of session they hold.

@ProviderFor(offlinePreview)
final offlinePreviewProvider = OfflinePreviewProvider._();

/// Whether the app runs the offline preview: the fixture account with every
/// network to explore. Only `previewOverrides` sets it; screens read it to
/// label the preview, never to ask what kind of session they hold.

final class OfflinePreviewProvider extends $FunctionalProvider<bool, bool, bool>
    with $Provider<bool> {
  /// Whether the app runs the offline preview: the fixture account with every
  /// network to explore. Only `previewOverrides` sets it; screens read it to
  /// label the preview, never to ask what kind of session they hold.
  OfflinePreviewProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'offlinePreviewProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$offlinePreviewHash();

  @$internal
  @override
  $ProviderElement<bool> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  bool create(Ref ref) {
    return offlinePreview(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$offlinePreviewHash() => r'f3af637ecfe075622830d35f7728e92749bd0ac5';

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

String _$preferencesHash() => r'b58125cc8238df34853a67bc1eb8d175d9fc3e2e';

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

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.

@ProviderFor(WebNotifications)
final webNotificationsProvider = WebNotificationsProvider._();

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.
final class WebNotificationsProvider
    extends $NotifierProvider<WebNotifications, bool> {
  /// Browser notifications for new messages while the tab is in the
  /// background (#95). Off until the user turns them on in Settings, which
  /// asks the browser; saved on this device.
  WebNotificationsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'webNotificationsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$webNotificationsHash();

  @$internal
  @override
  WebNotifications create() => WebNotifications();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$webNotificationsHash() => r'6eb23671913102d3f0bbf3d355c3275dc72d9e6e';

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.

abstract class _$WebNotifications extends $Notifier<bool> {
  bool build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<bool, bool>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<bool, bool>,
              bool,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(SelectedChat)
final selectedChatProvider = SelectedChatProvider._();

final class SelectedChatProvider
    extends $NotifierProvider<SelectedChat, Selection?> {
  SelectedChatProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'selectedChatProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$selectedChatHash();

  @$internal
  @override
  SelectedChat create() => SelectedChat();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Selection? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Selection?>(value),
    );
  }
}

String _$selectedChatHash() => r'62ecc22b9b1bce046f507bb406f64fc5c704b12e';

abstract class _$SelectedChat extends $Notifier<Selection?> {
  Selection? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Selection?, Selection?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Selection?, Selection?>,
              Selection?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(_mediaPool)
final _mediaPoolProvider = _MediaPoolProvider._();

final class _MediaPoolProvider extends $FunctionalProvider<_Pool, _Pool, _Pool>
    with $Provider<_Pool> {
  _MediaPoolProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'_mediaPoolProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$_mediaPoolHash();

  @$internal
  @override
  $ProviderElement<_Pool> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  _Pool create(Ref ref) {
    return _mediaPool(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(_Pool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<_Pool>(value),
    );
  }
}

String _$_mediaPoolHash() => r'7412f8feae008628a1bd7e60200af00e606dfe3f';

/// A photo, thumbnail or file, shared by every widget showing it. The SDK's
/// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
/// this keeps the bytes only while something on screen needs them.

@ProviderFor(mediaBytes)
final mediaBytesProvider = MediaBytesFamily._();

/// A photo, thumbnail or file, shared by every widget showing it. The SDK's
/// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
/// this keeps the bytes only while something on screen needs them.

final class MediaBytesProvider
    extends
        $FunctionalProvider<
          AsyncValue<Uint8List>,
          Uint8List,
          FutureOr<Uint8List>
        >
    with $FutureModifier<Uint8List>, $FutureProvider<Uint8List> {
  /// A photo, thumbnail or file, shared by every widget showing it. The SDK's
  /// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
  /// this keeps the bytes only while something on screen needs them.
  MediaBytesProvider._({
    required MediaBytesFamily super.from,
    required (LoomSession, String, {int? width, int? height}) super.argument,
  }) : super(
         retry: noRetry,
         name: r'mediaBytesProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$mediaBytesHash();

  @override
  String toString() {
    return r'mediaBytesProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $FutureProviderElement<Uint8List> $createElement($ProviderPointer pointer) =>
      $FutureProviderElement(pointer);

  @override
  FutureOr<Uint8List> create(Ref ref) {
    final argument =
        this.argument as (LoomSession, String, {int? width, int? height});
    return mediaBytes(
      ref,
      argument.$1,
      argument.$2,
      width: argument.width,
      height: argument.height,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is MediaBytesProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$mediaBytesHash() => r'75e45a6685784ff20817887d4f8efcf82822c73c';

/// A photo, thumbnail or file, shared by every widget showing it. The SDK's
/// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
/// this keeps the bytes only while something on screen needs them.

final class MediaBytesFamily extends $Family
    with
        $FunctionalFamilyOverride<
          FutureOr<Uint8List>,
          (LoomSession, String, {int? width, int? height})
        > {
  MediaBytesFamily._()
    : super(
        retry: noRetry,
        name: r'mediaBytesProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// A photo, thumbnail or file, shared by every widget showing it. The SDK's
  /// media store (IndexedDB on web, SQLite elsewhere) keeps it across reloads;
  /// this keeps the bytes only while something on screen needs them.

  MediaBytesProvider call(
    LoomSession session,
    String source, {
    int? width,
    int? height,
  }) => MediaBytesProvider._(
    argument: (session, source, width: width, height: height),
    from: this,
  );

  @override
  String toString() => r'mediaBytesProvider';
}

/// The app's one HTTP client, closed with the provider container. Tests
/// override it with a `MockClient`.

@ProviderFor(httpClient)
final httpClientProvider = HttpClientProvider._();

/// The app's one HTTP client, closed with the provider container. Tests
/// override it with a `MockClient`.

final class HttpClientProvider
    extends $FunctionalProvider<http.Client, http.Client, http.Client>
    with $Provider<http.Client> {
  /// The app's one HTTP client, closed with the provider container. Tests
  /// override it with a `MockClient`.
  HttpClientProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'httpClientProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$httpClientHash();

  @$internal
  @override
  $ProviderElement<http.Client> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  http.Client create(Ref ref) {
    return httpClient(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(http.Client value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<http.Client>(value),
    );
  }
}

String _$httpClientHash() => r'7ec49beae0f15115de79f9aa98dbd250130e26d8';

/// The preview service's card for a link, kept like [mediaBytes].

@ProviderFor(linkPreview)
final linkPreviewProvider = LinkPreviewFamily._();

/// The preview service's card for a link, kept like [mediaBytes].

final class LinkPreviewProvider
    extends
        $FunctionalProvider<
          AsyncValue<LinkPreview?>,
          LinkPreview?,
          FutureOr<LinkPreview?>
        >
    with $FutureModifier<LinkPreview?>, $FutureProvider<LinkPreview?> {
  /// The preview service's card for a link, kept like [mediaBytes].
  LinkPreviewProvider._({
    required LinkPreviewFamily super.from,
    required (LoomSession, String, {String? shown}) super.argument,
  }) : super(
         retry: noRetry,
         name: r'linkPreviewProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$linkPreviewHash();

  @override
  String toString() {
    return r'linkPreviewProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $FutureProviderElement<LinkPreview?> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<LinkPreview?> create(Ref ref) {
    final argument = this.argument as (LoomSession, String, {String? shown});
    return linkPreview(ref, argument.$1, argument.$2, shown: argument.shown);
  }

  @override
  bool operator ==(Object other) {
    return other is LinkPreviewProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$linkPreviewHash() => r'f8d7eecb2771e396a379827b7868e00e2020beaa';

/// The preview service's card for a link, kept like [mediaBytes].

final class LinkPreviewFamily extends $Family
    with
        $FunctionalFamilyOverride<
          FutureOr<LinkPreview?>,
          (LoomSession, String, {String? shown})
        > {
  LinkPreviewFamily._()
    : super(
        retry: noRetry,
        name: r'linkPreviewProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The preview service's card for a link, kept like [mediaBytes].

  LinkPreviewProvider call(LoomSession session, String url, {String? shown}) =>
      LinkPreviewProvider._(argument: (session, url, shown: shown), from: this);

  @override
  String toString() => r'linkPreviewProvider';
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

String _$syncStatusHash() => r'9e95b44c742b8d5d1e1884c52c38899b00485b0e';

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

/// Who is typing in one room (never this account). Disposing it when the
/// chat closes cancels the core's stream, which drops the SDK handler.

@ProviderFor(typing)
final typingProvider = TypingFamily._();

/// Who is typing in one room (never this account). Disposing it when the
/// chat closes cancels the core's stream, which drops the SDK handler.

final class TypingProvider
    extends
        $FunctionalProvider<
          AsyncValue<List<Typer>>,
          List<Typer>,
          Stream<List<Typer>>
        >
    with $FutureModifier<List<Typer>>, $StreamProvider<List<Typer>> {
  /// Who is typing in one room (never this account). Disposing it when the
  /// chat closes cancels the core's stream, which drops the SDK handler.
  TypingProvider._({
    required TypingFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: noRetry,
         name: r'typingProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$typingHash();

  @override
  String toString() {
    return r'typingProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $StreamProviderElement<List<Typer>> $createElement(
    $ProviderPointer pointer,
  ) => $StreamProviderElement(pointer);

  @override
  Stream<List<Typer>> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return typing(ref, argument.$1, argument.$2);
  }

  @override
  bool operator ==(Object other) {
    return other is TypingProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$typingHash() => r'0a758ac9291789a86d64d1a7f7ea3286b94fae30';

/// Who is typing in one room (never this account). Disposing it when the
/// chat closes cancels the core's stream, which drops the SDK handler.

final class TypingFamily extends $Family
    with $FunctionalFamilyOverride<Stream<List<Typer>>, (LoomSession, String)> {
  TypingFamily._()
    : super(
        retry: noRetry,
        name: r'typingProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Who is typing in one room (never this account). Disposing it when the
  /// chat closes cancels the core's stream, which drops the SDK handler.

  TypingProvider call(LoomSession session, String roomId) =>
      TypingProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'typingProvider';
}

/// The room list, cached on the device so the inbox paints before sync.

@ProviderFor(RoomList)
final roomListProvider = RoomListFamily._();

/// The room list, cached on the device so the inbox paints before sync.
final class RoomListProvider
    extends $StreamNotifierProvider<RoomList, IList<RoomSummary>> {
  /// The room list, cached on the device so the inbox paints before sync.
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
  RoomList create() => RoomList();

  @override
  bool operator ==(Object other) {
    return other is RoomListProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$roomListHash() => r'e4b65eefbe4021be542951222e44b6b79b80f654';

/// The room list, cached on the device so the inbox paints before sync.

final class RoomListFamily extends $Family
    with
        $ClassFamilyOverride<
          RoomList,
          AsyncValue<IList<RoomSummary>>,
          IList<RoomSummary>,
          Stream<IList<RoomSummary>>,
          LoomSession
        > {
  RoomListFamily._()
    : super(
        retry: noRetry,
        name: r'roomListProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The room list, cached on the device so the inbox paints before sync.

  RoomListProvider call(LoomSession session) =>
      RoomListProvider._(argument: session, from: this);

  @override
  String toString() => r'roomListProvider';
}

/// The room list, cached on the device so the inbox paints before sync.

abstract class _$RoomList extends $StreamNotifier<IList<RoomSummary>> {
  late final _$args = ref.$arg as LoomSession;
  LoomSession get session => _$args;

  Stream<IList<RoomSummary>> build(LoomSession session);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<AsyncValue<IList<RoomSummary>>, IList<RoomSummary>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<IList<RoomSummary>>, IList<RoomSummary>>,
              AsyncValue<IList<RoomSummary>>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}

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

String _$manualPeopleHash() => r'b9e37469823164a5e9b1fae993d040a762f2f0f1';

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

@ProviderFor(inboxRows)
final inboxRowsProvider = InboxRowsFamily._();

final class InboxRowsProvider
    extends
        $FunctionalProvider<
          AsyncValue<IList<ThreadRow>>,
          AsyncValue<IList<ThreadRow>>,
          AsyncValue<IList<ThreadRow>>
        >
    with $Provider<AsyncValue<IList<ThreadRow>>> {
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
  $ProviderElement<AsyncValue<IList<ThreadRow>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<IList<ThreadRow>> create(Ref ref) {
    final argument = this.argument as (LoomSession, {bool all});
    return inboxRows(ref, argument.$1, all: argument.all);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<IList<ThreadRow>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<IList<ThreadRow>>>(value),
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

String _$inboxRowsHash() => r'5e1197fc581c8d83da735fd2abcbb880bd343c84';

final class InboxRowsFamily extends $Family
    with
        $FunctionalFamilyOverride<
          AsyncValue<IList<ThreadRow>>,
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

String _$contactsHash() => r'e185823f5087135ea0a7a83c822cca799f4c4df8';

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

/// One room's timeline; the newest 60 events are cached for offline opening.

@ProviderFor(Timeline)
final timelineProvider = TimelineFamily._();

/// One room's timeline; the newest 60 events are cached for offline opening.
final class TimelineProvider
    extends $StreamNotifierProvider<Timeline, IList<Event>> {
  /// One room's timeline; the newest 60 events are cached for offline opening.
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
  Timeline create() => Timeline();

  @override
  bool operator ==(Object other) {
    return other is TimelineProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineHash() => r'f453bdd90df1a6331adb2069ffdf508e4fd63a1e';

/// One room's timeline; the newest 60 events are cached for offline opening.

final class TimelineFamily extends $Family
    with
        $ClassFamilyOverride<
          Timeline,
          AsyncValue<IList<Event>>,
          IList<Event>,
          Stream<IList<Event>>,
          (LoomSession, String)
        > {
  TimelineFamily._()
    : super(
        retry: noRetry,
        name: r'timelineProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// One room's timeline; the newest 60 events are cached for offline opening.

  TimelineProvider call(LoomSession session, String roomId) =>
      TimelineProvider._(argument: (session, roomId), from: this);

  @override
  String toString() => r'timelineProvider';
}

/// One room's timeline; the newest 60 events are cached for offline opening.

abstract class _$Timeline extends $StreamNotifier<IList<Event>> {
  late final _$args = ref.$arg as (LoomSession, String);
  LoomSession get session => _$args.$1;
  String get roomId => _$args.$2;

  Stream<IList<Event>> build(LoomSession session, String roomId);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<AsyncValue<IList<Event>>, IList<Event>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<IList<Event>>, IList<Event>>,
              AsyncValue<IList<Event>>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}

@ProviderFor(mergedConversation)
final mergedConversationProvider = MergedConversationFamily._();

final class MergedConversationProvider
    extends
        $FunctionalProvider<
          AsyncValue<IList<Event>>,
          AsyncValue<IList<Event>>,
          AsyncValue<IList<Event>>
        >
    with $Provider<AsyncValue<IList<Event>>> {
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
  $ProviderElement<AsyncValue<IList<Event>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<IList<Event>> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return mergedConversation(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<IList<Event>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<IList<Event>>>(value),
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
    r'ec7110247166534706b24752596f335677bd90ad';

final class MergedConversationFamily extends $Family
    with
        $FunctionalFamilyOverride<
          AsyncValue<IList<Event>>,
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

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

@ProviderFor(now)
final nowProvider = NowFamily._();

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

final class NowProvider
    extends $FunctionalProvider<DateTime, DateTime, DateTime>
    with $Provider<DateTime> {
  /// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
  /// Riverpod pausing hidden consumers stop the timer for labels off screen.
  NowProvider._({required NowFamily super.from, required Tick super.argument})
    : super(
        retry: null,
        name: r'nowProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$nowHash();

  @override
  String toString() {
    return r'nowProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $ProviderElement<DateTime> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  DateTime create(Ref ref) {
    final argument = this.argument as Tick;
    return now(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DateTime value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DateTime>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is NowProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$nowHash() => r'03ae3e3f787c91aae816b7bd54bf665d0a48806b';

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

final class NowFamily extends $Family
    with $FunctionalFamilyOverride<DateTime, Tick> {
  NowFamily._()
    : super(
        retry: null,
        name: r'nowProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
  /// Riverpod pausing hidden consumers stop the timer for labels off screen.

  NowProvider call(Tick tick) => NowProvider._(argument: tick, from: this);

  @override
  String toString() => r'nowProvider';
}
