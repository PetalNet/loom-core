// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'timeline_row.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The row a `ProviderScope` around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.

@ProviderFor(currentRowKey)
final currentRowKeyProvider = CurrentRowKeyProvider._();

/// The row a `ProviderScope` around one timeline row stands for (#291), so
/// the row itself is const and rebuilds only when its own data changes.

final class CurrentRowKeyProvider
    extends $FunctionalProvider<RowKey, RowKey, RowKey>
    with $Provider<RowKey> {
  /// The row a `ProviderScope` around one timeline row stands for (#291), so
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

/// Every row of a person's merged timeline, by key (#291). It combines the
/// snapshot's derived maps with the view state, so opening a bubble's time
/// reuses the maps and changes only the rows it touches.

@ProviderFor(timelineRows)
final timelineRowsProvider = TimelineRowsFamily._();

/// Every row of a person's merged timeline, by key (#291). It combines the
/// snapshot's derived maps with the view state, so opening a bubble's time
/// reuses the maps and changes only the rows it touches.

final class TimelineRowsProvider
    extends
        $FunctionalProvider<
          IMap<RowKey, TimelineRow>,
          IMap<RowKey, TimelineRow>,
          IMap<RowKey, TimelineRow>
        >
    with $Provider<IMap<RowKey, TimelineRow>> {
  /// Every row of a person's merged timeline, by key (#291). It combines the
  /// snapshot's derived maps with the view state, so opening a bubble's time
  /// reuses the maps and changes only the rows it touches.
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

String _$timelineRowsHash() => r'be177aa24b55ca12992ae45c6d9d848ebc601398';

/// Every row of a person's merged timeline, by key (#291). It combines the
/// snapshot's derived maps with the view state, so opening a bubble's time
/// reuses the maps and changes only the rows it touches.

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

  /// Every row of a person's merged timeline, by key (#291). It combines the
  /// snapshot's derived maps with the view state, so opening a bubble's time
  /// reuses the maps and changes only the rows it touches.

  TimelineRowsProvider call(LoomSession session, String personId) =>
      TimelineRowsProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'timelineRowsProvider';
}
