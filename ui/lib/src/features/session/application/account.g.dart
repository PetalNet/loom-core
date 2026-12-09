// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'account.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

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
