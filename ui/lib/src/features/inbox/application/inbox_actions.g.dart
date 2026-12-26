// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'inbox_actions.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Runs the inbox's chat actions. Its state is the contact whose last action
/// failed: their row says so in place of its preview until the next action
/// (no snackbars, Eli).

@ProviderFor(InboxActions)
final inboxActionsProvider = InboxActionsProvider._();

/// Runs the inbox's chat actions. Its state is the contact whose last action
/// failed: their row says so in place of its preview until the next action
/// (no snackbars, Eli).
final class InboxActionsProvider
    extends $NotifierProvider<InboxActions, String?> {
  /// Runs the inbox's chat actions. Its state is the contact whose last action
  /// failed: their row says so in place of its preview until the next action
  /// (no snackbars, Eli).
  InboxActionsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'inboxActionsProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[inboxPicksProvider],
        $allTransitiveDependencies: <ProviderOrFamily>{
          InboxActionsProvider.$allTransitiveDependencies0,
          InboxActionsProvider.$allTransitiveDependencies1,
          InboxActionsProvider.$allTransitiveDependencies2,
          InboxActionsProvider.$allTransitiveDependencies3,
        },
      );

  static final $allTransitiveDependencies0 = inboxPicksProvider;
  static final $allTransitiveDependencies1 =
      InboxPicksProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 =
      InboxPicksProvider.$allTransitiveDependencies1;
  static final $allTransitiveDependencies3 =
      InboxPicksProvider.$allTransitiveDependencies2;

  @override
  String debugGetCreateSourceHash() => _$inboxActionsHash();

  @$internal
  @override
  InboxActions create() => InboxActions();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(String? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<String?>(value),
    );
  }
}

String _$inboxActionsHash() => r'22fe57839ecfaf6807eb1122585226754d57bc28';

/// Runs the inbox's chat actions. Its state is the contact whose last action
/// failed: their row says so in place of its preview until the next action
/// (no snackbars, Eli).

abstract class _$InboxActions extends $Notifier<String?> {
  String? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<String?, String?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<String?, String?>,
              String?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
