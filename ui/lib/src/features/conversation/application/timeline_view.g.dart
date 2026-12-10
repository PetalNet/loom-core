// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'timeline_view.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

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
