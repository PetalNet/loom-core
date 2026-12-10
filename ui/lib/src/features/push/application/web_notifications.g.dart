// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'web_notifications.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.

@ProviderFor(WebNotifications)
final webNotificationsProvider = WebNotificationsProvider._();

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.
final class WebNotificationsProvider
    extends $NotifierProvider<WebNotifications, bool> {
  /// Browser notifications for new messages while the tab is in the
  /// background (#95). Off until the user turns them on in Settings, which
  /// asks the browser; saved on this device.
  WebNotificationsProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'webNotificationsProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$webNotificationsHash();

  @$internal
  @override
  WebNotifications create() => WebNotifications();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$webNotificationsHash() => r'6eb23671913102d3f0bbf3d355c3275dc72d9e6e';

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.

abstract class _$WebNotifications extends $Notifier<bool> {
  bool build();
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
    return element.handleCreate(ref, build);
  }
}
