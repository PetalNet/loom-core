// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'inbox_rows.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning

@ProviderFor(SelectedChat)
final selectedChatProvider = SelectedChatProvider._();

final class SelectedChatProvider
    extends $NotifierProvider<SelectedChat, Selection?> {
  SelectedChatProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'selectedChatProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$selectedChatHash();

  @$internal
  @override
  SelectedChat create() => SelectedChat();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Selection? value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Selection?>(value),
    );
  }
}

String _$selectedChatHash() => r'62ecc22b9b1bce046f507bb406f64fc5c704b12e';

abstract class _$SelectedChat extends $Notifier<Selection?> {
  Selection? build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<Selection?, Selection?>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<Selection?, Selection?>,
              Selection?,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}

@ProviderFor(inboxRows)
final inboxRowsProvider = InboxRowsFamily._();

final class InboxRowsProvider
    extends
        $FunctionalProvider<
          AsyncValue<IList<ThreadRow>>,
          AsyncValue<IList<ThreadRow>>,
          AsyncValue<IList<ThreadRow>>
        >
    with $Provider<AsyncValue<IList<ThreadRow>>> {
  InboxRowsProvider._({
    required InboxRowsFamily super.from,
    required (LoomSession, {bool all}) super.argument,
  }) : super(
         retry: null,
         name: r'inboxRowsProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$inboxRowsHash();

  @override
  String toString() {
    return r'inboxRowsProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $ProviderElement<AsyncValue<IList<ThreadRow>>> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  AsyncValue<IList<ThreadRow>> create(Ref ref) {
    final argument = this.argument as (LoomSession, {bool all});
    return inboxRows(ref, argument.$1, all: argument.all);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(AsyncValue<IList<ThreadRow>> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<AsyncValue<IList<ThreadRow>>>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is InboxRowsProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$inboxRowsHash() => r'e4e173d21140c61ece0b6d03dede31c90f0716b0';

final class InboxRowsFamily extends $Family
    with
        $FunctionalFamilyOverride<
          AsyncValue<IList<ThreadRow>>,
          (LoomSession, {bool all})
        > {
  InboxRowsFamily._()
    : super(
        retry: null,
        name: r'inboxRowsProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  InboxRowsProvider call(LoomSession session, {bool all = false}) =>
      InboxRowsProvider._(argument: (session, all: all), from: this);

  @override
  String toString() => r'inboxRowsProvider';
}
