// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'channels_notice.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Whether Chats says that chats went to Channels by themselves (#42). It is
/// said once on each device: until it is dismissed, or Loom is next started.
/// The address book finds the first time under [chatsLeftKey].

@ProviderFor(ChannelsNotice)
final channelsNoticeProvider = ChannelsNoticeFamily._();

/// Whether Chats says that chats went to Channels by themselves (#42). It is
/// said once on each device: until it is dismissed, or Loom is next started.
/// The address book finds the first time under [chatsLeftKey].
final class ChannelsNoticeProvider
    extends $NotifierProvider<ChannelsNotice, bool> {
  /// Whether Chats says that chats went to Channels by themselves (#42). It is
  /// said once on each device: until it is dismissed, or Loom is next started.
  /// The address book finds the first time under [chatsLeftKey].
  ChannelsNoticeProvider._({
    required ChannelsNoticeFamily super.from,
    required LoomSession super.argument,
  }) : super(
         retry: null,
         name: r'channelsNoticeProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$channelsNoticeHash();

  @override
  String toString() {
    return r'channelsNoticeProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  ChannelsNotice create() => ChannelsNotice();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ChannelsNoticeProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$channelsNoticeHash() => r'813d4e9f1a565a41f9be7466b059cc49ac6a28dd';

/// Whether Chats says that chats went to Channels by themselves (#42). It is
/// said once on each device: until it is dismissed, or Loom is next started.
/// The address book finds the first time under [chatsLeftKey].

final class ChannelsNoticeFamily extends $Family
    with $ClassFamilyOverride<ChannelsNotice, bool, bool, bool, LoomSession> {
  ChannelsNoticeFamily._()
    : super(
        retry: null,
        name: r'channelsNoticeProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// Whether Chats says that chats went to Channels by themselves (#42). It is
  /// said once on each device: until it is dismissed, or Loom is next started.
  /// The address book finds the first time under [chatsLeftKey].

  ChannelsNoticeProvider call(LoomSession session) =>
      ChannelsNoticeProvider._(argument: session, from: this);

  @override
  String toString() => r'channelsNoticeProvider';
}

/// Whether Chats says that chats went to Channels by themselves (#42). It is
/// said once on each device: until it is dismissed, or Loom is next started.
/// The address book finds the first time under [chatsLeftKey].

abstract class _$ChannelsNotice extends $Notifier<bool> {
  late final _$args = ref.$arg as LoomSession;
  LoomSession get session => _$args;

  bool build(LoomSession session);
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<bool, bool>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<bool, bool>,
              bool,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, () => build(_$args));
  }
}
