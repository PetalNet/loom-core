// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'inbox_view.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(inboxStart)
final inboxStartProvider = InboxStartProvider._();

final class InboxStartProvider
    extends $FunctionalProvider<InboxStart, InboxStart, InboxStart>
    with $Provider<InboxStart> {
  InboxStartProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxStartProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[],
        $allTransitiveDependencies: <ProviderOrFamily>[],
      );

  @override
  String debugGetCreateSourceHash() => _$inboxStartHash();

  @$internal
  @override
  $ProviderElement<InboxStart> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  InboxStart create(Ref ref) {
    return inboxStart(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(InboxStart value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<InboxStart>(value),
    );
  }
}

String _$inboxStartHash() => r'73aa5177636b5d7ae3ebc2b25beec1e3c857232e';

@ProviderFor(InboxFilters)
final inboxFiltersProvider = InboxFiltersProvider._();

final class InboxFiltersProvider
    extends $NotifierProvider<InboxFilters, InboxFilter> {
  InboxFiltersProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxFiltersProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[inboxStartProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          InboxFiltersProvider.$allTransitiveDependencies0,
        ],
      );

  static final $allTransitiveDependencies0 = inboxStartProvider;

  @override
  String debugGetCreateSourceHash() => _$inboxFiltersHash();

  @$internal
  @override
  InboxFilters create() => InboxFilters();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(InboxFilter value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<InboxFilter>(value),
    );
  }
}

String _$inboxFiltersHash() => r'7868fbd20180c5f1d20f40600b51b1b63c0f4a06';

abstract class _$InboxFilters extends $Notifier<InboxFilter> {
  InboxFilter build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<InboxFilter, InboxFilter>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<InboxFilter, InboxFilter>,
              InboxFilter,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(inboxView)
final inboxViewProvider = InboxViewProvider._();

final class InboxViewProvider
    extends $FunctionalProvider<InboxView, InboxView, InboxView>
    with $Provider<InboxView> {
  InboxViewProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxViewProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[inboxFiltersProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          InboxViewProvider.$allTransitiveDependencies0,
          InboxViewProvider.$allTransitiveDependencies1,
        ],
      );

  static final $allTransitiveDependencies0 = inboxFiltersProvider;
  static final $allTransitiveDependencies1 =
      InboxFiltersProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$inboxViewHash();

  @$internal
  @override
  $ProviderElement<InboxView> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  InboxView create(Ref ref) {
    return inboxView(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(InboxView value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<InboxView>(value),
    );
  }
}

String _$inboxViewHash() => r'2cf0ed7eb6df4d1b07af18d0d1801b67e9f853c6';

/// The chats ticked by their photos (#423), by contact ID. Only rows on screen
/// count: a search, folder or account filter that hides a ticked chat also
/// lets go of its tick, so the bar never acts on a chat that cannot be seen.

@ProviderFor(InboxPicks)
final inboxPicksProvider = InboxPicksProvider._();

/// The chats ticked by their photos (#423), by contact ID. Only rows on screen
/// count: a search, folder or account filter that hides a ticked chat also
/// lets go of its tick, so the bar never acts on a chat that cannot be seen.
final class InboxPicksProvider
    extends $NotifierProvider<InboxPicks, ISet<String>> {
  /// The chats ticked by their photos (#423), by contact ID. Only rows on screen
  /// count: a search, folder or account filter that hides a ticked chat also
  /// lets go of its tick, so the bar never acts on a chat that cannot be seen.
  InboxPicksProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxPicksProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[inboxViewProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          InboxPicksProvider.$allTransitiveDependencies0,
          InboxPicksProvider.$allTransitiveDependencies1,
          InboxPicksProvider.$allTransitiveDependencies2,
        ],
      );

  static final $allTransitiveDependencies0 = inboxViewProvider;
  static final $allTransitiveDependencies1 =
      InboxViewProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      InboxViewProvider.$allTransitiveDependencies1;

  @override
  String debugGetCreateSourceHash() => _$inboxPicksHash();

  @$internal
  @override
  InboxPicks create() => InboxPicks();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ISet<String> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ISet<String>>(value),
    );
  }
}

String _$inboxPicksHash() => r'e67d6add80afef70f31ac5b97ef492a97954c0c4';

/// The chats ticked by their photos (#423), by contact ID. Only rows on screen
/// count: a search, folder or account filter that hides a ticked chat also
/// lets go of its tick, so the bar never acts on a chat that cannot be seen.

abstract class _$InboxPicks extends $Notifier<ISet<String>> {
  ISet<String> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ISet<String>, ISet<String>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ISet<String>, ISet<String>>,
              ISet<String>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(inboxRow)
final inboxRowProvider = InboxRowProvider._();

final class InboxRowProvider
    extends $FunctionalProvider<InboxRowSpec, InboxRowSpec, InboxRowSpec>
    with $Provider<InboxRowSpec> {
  InboxRowProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxRowProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[],
        $allTransitiveDependencies: <ProviderOrFamily>[],
      );

  @override
  String debugGetCreateSourceHash() => _$inboxRowHash();

  @$internal
  @override
  $ProviderElement<InboxRowSpec> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  InboxRowSpec create(Ref ref) {
    return inboxRow(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(InboxRowSpec value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<InboxRowSpec>(value),
    );
  }
}

String _$inboxRowHash() => r'5048b4bcada38eeaa67bd3dd3b78e0cf579c4c25';
