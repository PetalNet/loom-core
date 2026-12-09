// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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

String _$mediaBytesHash() => r'cce53308b4123506267e9eb21c81fdb62c2c0eda';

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

String _$timelineHash() => r'ebc4dfd18315aea4643d6b7aba725c8619fbd2b4';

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
