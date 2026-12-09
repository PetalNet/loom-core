// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'storage.dart';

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

/// Null on native, and on a web browser that couldn't make a key.

@ProviderFor(cacheSeal)
final cacheSealProvider = CacheSealProvider._();

/// Null on native, and on a web browser that couldn't make a key.

final class CacheSealProvider
    extends $FunctionalProvider<CacheSeal?, CacheSeal?, CacheSeal?>
    with $Provider<CacheSeal?> {
  /// Null on native, and on a web browser that couldn't make a key.
  CacheSealProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'cacheSealProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$cacheSealHash();

  @$internal
  @override
  $ProviderElement<CacheSeal?> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  CacheSeal? create(Ref ref) {
    return cacheSeal(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(CacheSeal? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<CacheSeal?>(value),
    );
  }
}

String _$cacheSealHash() => r'736fa24f009936455ca02cbe5a971bd0d60c7b29';

/// Null when no device settings are injected (tests), or on a web browser
/// without a [CacheSeal]: nothing is persisted.

@ProviderFor(cacheStorage)
final cacheStorageProvider = CacheStorageProvider._();

/// Null when no device settings are injected (tests), or on a web browser
/// without a [CacheSeal]: nothing is persisted.

final class CacheStorageProvider
    extends
        $FunctionalProvider<
          Storage<String, String>?,
          Storage<String, String>?,
          Storage<String, String>?
        >
    with $Provider<Storage<String, String>?> {
  /// Null when no device settings are injected (tests), or on a web browser
  /// without a [CacheSeal]: nothing is persisted.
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

String _$cacheStorageHash() => r'562478f7747f4e15152b5884f0a76d4611f9f05d';
