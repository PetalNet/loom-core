import "dart:js_interop";

import "package:web/web.dart" as web;

@JS("loomFormationStart")
external JSNumber? get _handedOver;

/// Milliseconds since the epoch at which the formation timeline began.
///
/// `web/index.html` hands it over by setting `window.loomFormationStart`
/// (epoch ms, e.g. `Date.now() - video.currentTime * 1000` while its video
/// plays), so Flutter continues mid-timeline where the page's video is.
/// Without it, the timeline starts at the page's navigation,
/// `performance.timeOrigin`.
double formationEpochStart() =>
    _handedOver?.toDartDouble ?? web.window.performance.timeOrigin;

/// Tells `web/index.html` the splash is drawing the formation live, so it
/// can fade its video out. Flutter's first frames show late, with the time
/// they were built at, so the page waits for this rather than for
/// `flutter-first-frame`.
void formationLive() =>
    web.window.dispatchEvent(web.Event("loom-formation-live"));
