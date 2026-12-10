// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'providers.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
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
