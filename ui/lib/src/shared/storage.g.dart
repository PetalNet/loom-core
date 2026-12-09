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
