// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chat_history.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The open chat's timeline as it scrolls: paging, jumps, the unread pill,
/// and holding still what is being read.

@ProviderFor(ChatHistory)
final chatHistoryProvider = ChatHistoryProvider._();

/// The open chat's timeline as it scrolls: paging, jumps, the unread pill,
/// and holding still what is being read.
final class ChatHistoryProvider
    extends $NotifierProvider<ChatHistory, ChatHistoryState> {
  /// The open chat's timeline as it scrolls: paging, jumps, the unread pill,
  /// and holding still what is being read.
  ChatHistoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'chatHistoryProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[
          currentChatProvider,
          searchMatchesProvider,
          shownRoomProvider,
          shownTimelineProvider,
          chatControlsProvider,
          composerProvider,
          receiptsProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ChatHistoryProvider.$allTransitiveDependencies0,
          ChatHistoryProvider.$allTransitiveDependencies1,
          ChatHistoryProvider.$allTransitiveDependencies2,
          ChatHistoryProvider.$allTransitiveDependencies3,
          ChatHistoryProvider.$allTransitiveDependencies4,
          ChatHistoryProvider.$allTransitiveDependencies5,
          ChatHistoryProvider.$allTransitiveDependencies6,
          ChatHistoryProvider.$allTransitiveDependencies7,
          ChatHistoryProvider.$allTransitiveDependencies8,
          ChatHistoryProvider.$allTransitiveDependencies9,
          ChatHistoryProvider.$allTransitiveDependencies10,
          ChatHistoryProvider.$allTransitiveDependencies11,
          ChatHistoryProvider.$allTransitiveDependencies12,
        },
      );

  static final $allTransitiveDependencies0 = currentChatProvider;
  static final $allTransitiveDependencies1 = searchMatchesProvider;
  static final $allTransitiveDependencies2 = shownRoomProvider;
  static final $allTransitiveDependencies3 =
      ShownRoomProvider.$allTransitiveDependencies1;
  static final $allTransitiveDependencies4 =
      ShownRoomProvider.$allTransitiveDependencies2;
  static final $allTransitiveDependencies5 = shownTimelineProvider;
  static final $allTransitiveDependencies6 = chatControlsProvider;
  static final $allTransitiveDependencies7 =
      ChatControlsProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies8 = composerProvider;
  static final $allTransitiveDependencies9 = receiptsProvider;
  static final $allTransitiveDependencies10 =
      ReceiptsProvider.$allTransitiveDependencies5;
  static final $allTransitiveDependencies11 =
      ReceiptsProvider.$allTransitiveDependencies6;
  static final $allTransitiveDependencies12 =
      ReceiptsProvider.$allTransitiveDependencies7;

  @override
  String debugGetCreateSourceHash() => _$chatHistoryHash();

  @$internal
  @override
  ChatHistory create() => ChatHistory();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ChatHistoryState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ChatHistoryState>(value),
    );
  }
}

String _$chatHistoryHash() => r'a09dc36be61ab1b7b51ee300b3aee9dce26fd832';

/// The open chat's timeline as it scrolls: paging, jumps, the unread pill,
/// and holding still what is being read.

abstract class _$ChatHistory extends $Notifier<ChatHistoryState> {
  ChatHistoryState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ChatHistoryState, ChatHistoryState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ChatHistoryState, ChatHistoryState>,
              ChatHistoryState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
