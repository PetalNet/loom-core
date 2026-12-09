// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'room_list.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The room list, cached on the device so the inbox paints before sync.

@ProviderFor(RoomList)
final roomListProvider = RoomListFamily._();

/// The room list, cached on the device so the inbox paints before sync.
final class RoomListProvider
    extends $StreamNotifierProvider<RoomList, IList<RoomSummary>> {
  /// The room list, cached on the device so the inbox paints before sync.
  RoomListProvider._({
    required RoomListFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: noRetry,
         name: r'roomListProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$roomListHash();

  @override
  String toString() {
    return r'roomListProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  RoomList create() => RoomList();

  @override
  bool operator ==(Object other) {
    return other is RoomListProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$roomListHash() => r'bc409cf3bd3c9c0c1271c13d3da0faea696a58be';

/// The room list, cached on the device so the inbox paints before sync.

final class RoomListFamily extends $Family
    with
        $ClassFamilyOverride<
          RoomList,
          AsyncValue<IList<RoomSummary>>,
          IList<RoomSummary>,
          Stream<IList<RoomSummary>>,
          LoomSession
        > {
  RoomListFamily._()
    : super(
        retry: noRetry,
        name: r'roomListProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The room list, cached on the device so the inbox paints before sync.

  RoomListProvider call(LoomSession session) =>
      RoomListProvider._(argument: session, from: this);

  @override
  String toString() => r'roomListProvider';
}

/// The room list, cached on the device so the inbox paints before sync.

abstract class _$RoomList extends $StreamNotifier<IList<RoomSummary>> {
  late final _$args = ref.$arg as LoomSession;
  LoomSession get session => _$args;

  Stream<IList<RoomSummary>> build(LoomSession session);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref as $Ref<AsyncValue<IList<RoomSummary>>, IList<RoomSummary>>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<AsyncValue<IList<RoomSummary>>, IList<RoomSummary>>,
              AsyncValue<IList<RoomSummary>>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}
