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

/// Loads the deployed build.
void reload() => web.window.location.reload();
