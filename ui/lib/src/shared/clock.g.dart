// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'clock.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

@ProviderFor(now)
final nowProvider = NowFamily._();

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

final class NowProvider
    extends $FunctionalProvider<DateTime, DateTime, DateTime>
    with $Provider<DateTime> {
  /// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
  /// Riverpod pausing hidden consumers stop the timer for labels off screen.
  NowProvider._({required NowFamily super.from, required Tick super.argument})
    : super(
        retry: null,
        name: r'nowProvider',
        isAutoDispose: true,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$nowHash();

  @override
  String toString() {
    return r'nowProvider'
        ''
        '($argument)';
  }

  @$internal
  @override
  $ProviderElement<DateTime> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  DateTime create(Ref ref) {
    final argument = this.argument as Tick;
    return now(ref, argument);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(DateTime value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<DateTime>(value),
    );
  }

  @override
  bool operator ==(Object other) {
    return other is NowProvider && other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$nowHash() => r'03ae3e3f787c91aae816b7bd54bf665d0a48806b';

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.

final class NowFamily extends $Family
    with $FunctionalFamilyOverride<DateTime, Tick> {
  NowFamily._()
    : super(
        retry: null,
        name: r'nowProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
  /// Riverpod pausing hidden consumers stop the timer for labels off screen.

  NowProvider call(Tick tick) => NowProvider._(argument: tick, from: this);

  @override
  String toString() => r'nowProvider';
}
