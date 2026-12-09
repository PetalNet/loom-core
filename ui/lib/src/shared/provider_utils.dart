import "dart:async";

import "package:riverpod_annotation/riverpod_annotation.dart";

Duration? noRetry(int _, Object _) => null;

/// Riverpod helpers every feature shares (#296).
extension CacheForExtension on Ref {
  /// Keeps a loaded auto-dispose provider for [duration] after its last
  /// listener leaves (#287): scrolling back within that time is instant, and
  /// the bytes of rows long gone are freed. Call it once the load succeeded:
  /// a load still running or failed is dropped with its last listener, so
  /// the next one asks again.
  ///
  /// Unlike the Riverpod docs' version, the timer starts when the last
  /// listener leaves, not when the provider is created, so something on
  /// screen for longer than [duration] still gets the full grace period.
  void cacheFor(Duration duration) {
    final link = keepAlive();
    Timer? timer;
    onCancel(() => timer = Timer(duration, link.close));
    onResume(() => timer?.cancel());
    onDispose(() => timer?.cancel());
  }
}
