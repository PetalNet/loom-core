// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'preferences.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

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
