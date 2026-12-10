// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'media.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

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
