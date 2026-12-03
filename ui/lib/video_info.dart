import "dart:async";

import "package:flutter/foundation.dart";

import "video_source.dart";

/// Width, height and length in ms of a video, read by loading its metadata
/// in the player; nulls when the platform cannot read it. Never holds up a
/// send for more than a few seconds.
Future<(int?, int?, int?)> videoInfo(
  Uint8List bytes,
  String mimetype,
  String name,
) async {
  final (ctrl, release) = videoFromBytes(bytes, mimetype, name);
  try {
    await ctrl.initialize().timeout(const Duration(seconds: 5));
    final v = ctrl.value;
    final ms = v.duration.inMilliseconds;
    return (
      v.size.width > 0 ? v.size.width.round() : null,
      v.size.height > 0 ? v.size.height.round() : null,
      ms > 0 ? ms : null,
    );
  } on Object {
    return (null, null, null);
  } finally {
    unawaited(ctrl.dispose());
    release();
  }
}
