// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'composer.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The open chat's composer: its draft in the network being sent on, what is
/// staged beside it, and sending. In a thread, that thread's.

@ProviderFor(Composer)
final composerProvider = ComposerProvider._();

/// The open chat's composer: its draft in the network being sent on, what is
/// staged beside it, and sending. In a thread, that thread's.
final class ComposerProvider
    extends $NotifierProvider<Composer, ComposerState> {
  /// The open chat's composer: its draft in the network being sent on, what is
  /// staged beside it, and sending. In a thread, that thread's.
  ComposerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'composerProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[
          currentChatProvider,
          pickedRouteProvider,
          chatRouteProvider,
          shownRoomProvider,
          chatControlsProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ComposerProvider.$allTransitiveDependencies0,
          ComposerProvider.$allTransitiveDependencies1,
          ComposerProvider.$allTransitiveDependencies2,
          ComposerProvider.$allTransitiveDependencies3,
          ComposerProvider.$allTransitiveDependencies4,
          ComposerProvider.$allTransitiveDependencies5,
        },
      );

  static final $allTransitiveDependencies0 = currentChatProvider;
  static final $allTransitiveDependencies1 = pickedRouteProvider;
  static final $allTransitiveDependencies2 = chatRouteProvider;
  static final $allTransitiveDependencies3 = shownRoomProvider;
  static final $allTransitiveDependencies4 = chatControlsProvider;
  static final $allTransitiveDependencies5 =
      ChatControlsProvider.$allTransitiveDependencies0;

  @override
  String debugGetCreateSourceHash() => _$composerHash();

  @$internal
  @override
  Composer create() => Composer();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ComposerState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ComposerState>(value),
    );
  }
}

String _$composerHash() => r'39db4f75189f590682700a4cb4d2a04b1f7e9c0b';

/// The open chat's composer: its draft in the network being sent on, what is
/// staged beside it, and sending. In a thread, that thread's.

abstract class _$Composer extends $Notifier<ComposerState> {
  ComposerState build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ComposerState, ComposerState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ComposerState, ComposerState>,
              ComposerState,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
