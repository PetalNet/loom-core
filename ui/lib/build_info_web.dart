import "dart:js_interop";

import "package:web/web.dart" as web;

/// How often an open tab asks the site what it has deployed.
const _every = Duration(minutes: 5);

/// Emits true once `/version.json` (written by tool/deploy_web.sh, served
/// no-cache) names a commit other than [running], then stops. Failed or
/// missing fetches are retried on the next round.
Stream<bool> deployedChanged(String running) async* {
  while (true) {
    try {
      final res = await web.window
          .fetch("/version.json".toJS, web.RequestInit(cache: "no-store"))
          .toDart;
      if (res.ok) {
        final json = (await res.json().toDart).dartify();
        final commit = json is Map ? json["commit"] : null;
        if (commit is String && commit.isNotEmpty && commit != running) {
          yield true;
          return;
        }
      }
    } on Object {
      // Offline or not deployed by deploy_web.sh: ask again later.
    }
    await Future<void>.delayed(_every);
  }
}

@JS("loomReload")
external JSFunction? get _loomReload;

/// Loads the deployed build: through index.html's `loomReload`, which hands
/// over to the new release's service worker first, else a plain reload.
void reload() {
  final handOver = _loomReload;
  if (handOver != null) {
    handOver.callAsFunction();
  } else {
    web.window.location.reload();
  }
}
