// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'derived.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// What a chat derives from its snapshot once, for every row to select
/// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.
/// The person's merged timeline, oldest first, without what was hidden
/// here.

@ProviderFor(timelineList)
final timelineListProvider = TimelineListFamily._();

/// What a chat derives from its snapshot once, for every row to select
/// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.
/// The person's merged timeline, oldest first, without what was hidden
/// here.

final class TimelineListProvider
    extends $FunctionalProvider<IList<Event>, IList<Event>, IList<Event>>
    with $Provider<IList<Event>> {
  /// What a chat derives from its snapshot once, for every row to select
  /// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.
  /// The person's merged timeline, oldest first, without what was hidden
  /// here.
  TimelineListProvider._({
    required TimelineListFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'timelineListProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$timelineListHash();

  @override
  String toString() {
    return r'timelineListProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<IList<Event>> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  IList<Event> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return timelineList(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(IList<Event> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<IList<Event>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TimelineListProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineListHash() => r'e2bc731bcafa169f92c486f7e465e08e44c28ef7';

/// What a chat derives from its snapshot once, for every row to select
/// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.
/// The person's merged timeline, oldest first, without what was hidden
/// here.

final class TimelineListFamily extends $Family
    with $FunctionalFamilyOverride<IList<Event>, (LoomSession, String)> {
  TimelineListFamily._()
    : super(
        retry: null,
        name: r'timelineListProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// What a chat derives from its snapshot once, for every row to select
  /// from (#291 PR 2): opening a bubble's time or a jump's flash reuses them.
  /// The person's merged timeline, oldest first, without what was hidden
  /// here.

  TimelineListProvider call(LoomSession session, String personId) =>
      TimelineListProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'timelineListProvider';
}

/// D4 chip order: the network with the newest message first. Typing never
/// reorders; only a message does.

@ProviderFor(chipOrder)
final chipOrderProvider = ChipOrderFamily._();

/// D4 chip order: the network with the newest message first. Typing never
/// reorders; only a message does.

final class ChipOrderProvider
    extends
        $FunctionalProvider<IList<Endpoint>, IList<Endpoint>, IList<Endpoint>>
    with $Provider<IList<Endpoint>> {
  /// D4 chip order: the network with the newest message first. Typing never
  /// reorders; only a message does.
  ChipOrderProvider._({
    required ChipOrderFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'chipOrderProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$chipOrderHash();

  @override
  String toString() {
    return r'chipOrderProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<IList<Endpoint>> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  IList<Endpoint> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return chipOrder(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(IList<Endpoint> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<IList<Endpoint>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ChipOrderProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$chipOrderHash() => r'c7f0330ab19cd33076bfc2ad404e92b5118c8599';

/// D4 chip order: the network with the newest message first. Typing never
/// reorders; only a message does.

final class ChipOrderFamily extends $Family
    with $FunctionalFamilyOverride<IList<Endpoint>, (LoomSession, String)> {
  ChipOrderFamily._()
    : super(
        retry: null,
        name: r'chipOrderProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// D4 chip order: the network with the newest message first. Typing never
  /// reorders; only a message does.

  ChipOrderProvider call(LoomSession session, String personId) =>
      ChipOrderProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'chipOrderProvider';
}

@ProviderFor(timelineReaders)
final timelineReadersProvider = TimelineReadersFamily._();

final class TimelineReadersProvider
    extends
        $FunctionalProvider<TimelineReaders, TimelineReaders, TimelineReaders>
    with $Provider<TimelineReaders> {
  TimelineReadersProvider._({
    required TimelineReadersFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'timelineReadersProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$timelineReadersHash();

  @override
  String toString() {
    return r'timelineReadersProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<TimelineReaders> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  TimelineReaders create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return timelineReaders(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(TimelineReaders value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<TimelineReaders>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is TimelineReadersProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$timelineReadersHash() => r'c0ebd49d17271a6b991d47a1904562ffc489637a';

final class TimelineReadersFamily extends $Family
    with $FunctionalFamilyOverride<TimelineReaders, (LoomSession, String)> {
  TimelineReadersFamily._()
    : super(
        retry: null,
        name: r'timelineReadersProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  TimelineReadersProvider call(LoomSession session, String personId) =>
      TimelineReadersProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'timelineReadersProvider';
}

/// OpenBubbles' default iOS timeline, for Loom's single-part events.
/// OpenBubbles stores the thread originator at send time. Resolve already
/// loaded reply-to-reply relations to that same root without changing them.

@ProviderFor(replyPlacements)
final replyPlacementsProvider = ReplyPlacementsFamily._();

/// OpenBubbles' default iOS timeline, for Loom's single-part events.
/// OpenBubbles stores the thread originator at send time. Resolve already
/// loaded reply-to-reply relations to that same root without changing them.

final class ReplyPlacementsProvider
    extends
        $FunctionalProvider<
          IMap<RowKey, ReplyPlacement>,
          IMap<RowKey, ReplyPlacement>,
          IMap<RowKey, ReplyPlacement>
        >
    with $Provider<IMap<RowKey, ReplyPlacement>> {
  /// OpenBubbles' default iOS timeline, for Loom's single-part events.
  /// OpenBubbles stores the thread originator at send time. Resolve already
  /// loaded reply-to-reply relations to that same root without changing them.
  ReplyPlacementsProvider._({
    required ReplyPlacementsFamily super.from,
    required (LoomSession, String) super.argument,
  }) : super(
         retry: null,
         name: r'replyPlacementsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$replyPlacementsHash();

  @override
  String toString() {
    return r'replyPlacementsProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<IMap<RowKey, ReplyPlacement>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  IMap<RowKey, ReplyPlacement> create(Ref ref) {
    final argument = this.argument as (LoomSession, String);
    return replyPlacements(ref, argument.$1, argument.$2);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(IMap<RowKey, ReplyPlacement> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<IMap<RowKey, ReplyPlacement>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ReplyPlacementsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$replyPlacementsHash() => r'5bf45edd1ff0590443d700e907d4d8fd922a617b';

/// OpenBubbles' default iOS timeline, for Loom's single-part events.
/// OpenBubbles stores the thread originator at send time. Resolve already
/// loaded reply-to-reply relations to that same root without changing them.

final class ReplyPlacementsFamily extends $Family
    with
        $FunctionalFamilyOverride<
          IMap<RowKey, ReplyPlacement>,
          (LoomSession, String)
        > {
  ReplyPlacementsFamily._()
    : super(
        retry: null,
        name: r'replyPlacementsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// OpenBubbles' default iOS timeline, for Loom's single-part events.
  /// OpenBubbles stores the thread originator at send time. Resolve already
  /// loaded reply-to-reply relations to that same root without changing them.

  ReplyPlacementsProvider call(LoomSession session, String personId) =>
      ReplyPlacementsProvider._(argument: (session, personId), from: this);

  @override
  String toString() => r'replyPlacementsProvider';
}
