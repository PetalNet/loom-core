// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'timeline_row.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The row a [ProviderScope] around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.

@ProviderFor(currentRowKey)
final currentRowKeyProvider = CurrentRowKeyProvider._();

/// The row a [ProviderScope] around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.

final class CurrentRowKeyProvider
    extends $FunctionalProvider<RowKey, RowKey, RowKey>
    with $Provider<RowKey> {
  /// The row a [ProviderScope] around one timeline row stands for (#291), so
  /// the row itself is const and rebuilds only when its own data changes.
  CurrentRowKeyProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'currentRowKeyProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[],
        $allTransitiveDependencies: <ProviderOrFamily>[],
      );

  @override
  String debugGetCreateSourceHash() => _$currentRowKeyHash();

  @$internal
  @override
  $ProviderElement<RowKey> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  RowKey create(Ref ref) {
    return currentRowKey(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(RowKey value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<RowKey>(value),
    );
  }
}

String _$currentRowKeyHash() => r'8fdd62c29580a2962dc0d9e92044ce7fb36a0700';

@ProviderFor(TimelineView)
final timelineViewProvider = TimelineViewFamily._();

final class TimelineViewProvider
    extends $NotifierProvider<TimelineView, TimelineViewState> {
  TimelineViewProvider._({
    required TimelineViewFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'timelineViewProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$timelineViewHash();

  @override
  String toString() {
    return r'timelineViewProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  TimelineView create() => TimelineView();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(TimelineViewState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<TimelineViewState>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TimelineViewProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineViewHash() => r'd8ba55f18e043c3641449a567bb26bd7fa89121a';

final class TimelineViewFamily extends $Family
    with
        $ClassFamilyOverride<
          TimelineView,
          TimelineViewState,
          TimelineViewState,
          TimelineViewState,
          (LoomSession, String)
        > {
  TimelineViewFamily._()
    : super(
        retry: null,
        name: r'timelineViewProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  TimelineViewProvider call(LoomSession session, String personId) =>
      TimelineViewProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'timelineViewProvider';
}

abstract class _$TimelineView extends $Notifier<TimelineViewState> {
  late final _$args = ref.$arg as (LoomSession, String);
  LoomSession get session => _$args.$1;
  String get personId => _$args.$2;

  TimelineViewState build(LoomSession session, String personId);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<TimelineViewState, TimelineViewState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<TimelineViewState, TimelineViewState>,
              TimelineViewState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args.$1, _$args.$2));
  }
}

/// Every row of a person's merged timeline, by key, derived once per
/// snapshot (#291).

@ProviderFor(timelineRows)
final timelineRowsProvider = TimelineRowsFamily._();

/// Every row of a person's merged timeline, by key, derived once per
/// snapshot (#291).

final class TimelineRowsProvider
    extends
        $FunctionalProvider<
          IMap<RowKey, TimelineRow>,
          IMap<RowKey, TimelineRow>,
          IMap<RowKey, TimelineRow>
        >
    with $Provider<IMap<RowKey, TimelineRow>> {
  /// Every row of a person's merged timeline, by key, derived once per
  /// snapshot (#291).
  TimelineRowsProvider._({
    required TimelineRowsFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'timelineRowsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$timelineRowsHash();

  @override
  String toString() {
    return r'timelineRowsProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<IMap<RowKey, TimelineRow>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  IMap<RowKey, TimelineRow> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return timelineRows(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(IMap<RowKey, TimelineRow> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<IMap<RowKey, TimelineRow>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TimelineRowsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineRowsHash() => r'86e6292d8246f0224bd2064772f37a0b0d321416';

/// Every row of a person's merged timeline, by key, derived once per
/// snapshot (#291).

final class TimelineRowsFamily extends $Family
    with
        $FunctionalFamilyOverride<
          IMap<RowKey, TimelineRow>,
          (LoomSession, String)
        > {
  TimelineRowsFamily._()
    : super(
        retry: null,
        name: r'timelineRowsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Every row of a person's merged timeline, by key, derived once per
  /// snapshot (#291).

  TimelineRowsProvider call(LoomSession session, String personId) =>
      TimelineRowsProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'timelineRowsProvider';
}
