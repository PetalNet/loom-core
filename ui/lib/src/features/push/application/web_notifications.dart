import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../shared/storage.dart";

part "web_notifications.g.dart";

/// Browser notifications for new messages while the tab is in the
/// background (#95). Off until the user turns them on in Settings, which
/// asks the browser; saved on this device.
@Riverpod(keepAlive: true)
class WebNotifications extends _$WebNotifications {
  static const _key = "notify.web";
  @override
  bool build() => ref.watch(deviceSettingsProvider)?.getBool(_key) ?? false;
  Future<void> change({required bool enabled}) async {
    state = enabled;
    await ref.read(deviceSettingsProvider)?.setBool(_key, enabled);
  }
}
