import "package:web/web.dart" as web;

/// Milliseconds since the epoch at which the formation timeline began: the
/// page's navigation, when `web/index.html` starts the same formation, so a
/// later Flutter splash runs on the page's timeline.
double formationEpochStart() => web.window.performance.timeOrigin;

/// Whether `web/index.html`'s splash is still up. On web it carries the
/// first splash on its own: Flutter's splash draws only the ground under it.
bool pageSplashUp() => web.document.getElementById("splash") != null;

/// Shows [status] on the page splash's status line.
void pageSplashStatus(String status) =>
    web.document.querySelector("#splash .status")?.textContent = status;

/// Tells the page that the app's first screen is up, so its splash fades.
void pageSplashDone() =>
    web.window.dispatchEvent(web.Event("loom-app-ready"));
