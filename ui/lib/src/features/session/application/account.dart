import "dart:async";

import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../shared/debug.dart";
import "../../../shared/provider_utils.dart";
import "../../push/application/push.dart";
import "../data/live_session.dart";
import "../domain/session.dart";

part "account.g.dart";

@Riverpod(keepAlive: true, retry: noRetry)
class Account extends _$Account {
  final _leases = <void Function()>{};
  @override
  Future<LoomSession?> build() async {
    final LiveSession? s;
    try {
      s = await LiveSession.restore();
    } on Object catch (e) {
      trace("restore failed: $e");
      rethrow;
    }
    if (s != null) {
      unawaited(
        s.ready.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            if (ref.mounted && identical(state.value, s)) {
              state = AsyncError(error, stack);
            }
          },
        ),
      );
      unawaited(startPush().catchError((Object _) => false));
    }
    return s;
  }

  void replace(LoomSession next) {
    // The preview's fixture sessions can't receive pushes.
    if (!ref.read(offlinePreviewProvider)) {
      unawaited(startPush().catchError((Object _) => false));
    }
    if (identical(next, state.value)) return;
    for (final close in _leases.toList()) {
      close();
    }
    _leases.clear();
    state = AsyncData(next);
  }
}

/// Whether the app runs the offline preview: the fixture account with every
/// network to explore. Only `previewOverrides` sets it; screens read it to
/// label the preview, never to ask what kind of session they hold.
@Riverpod(keepAlive: true)
bool offlinePreview(Ref ref) => false;

extension RetainSession on Ref {
  // Navigation must not restart a native stream: FRB cancellation does not
  // yet stop the Rust listener. Release the Dart cache when this account is
  // replaced.
  void retainSession(LoomSession session) {
    if (!identical(read(accountProvider).value, session)) return;
    final leases = read(accountProvider.notifier)._leases;
    final close = keepAlive().close;
    leases.add(close);
    onDispose(() => leases.remove(close));
  }
}
