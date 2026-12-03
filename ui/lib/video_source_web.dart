import "dart:js_interop";
import "dart:typed_data";

import "package:video_player/video_player.dart";
import "package:web/web.dart" as web;

/// A controller over [bytes] through a Blob URL, and a callback that
/// revokes it.
(VideoPlayerController, void Function()) videoFromBytes(
  Uint8List bytes,
  String mimetype,
  String name,
) {
  final url = web.URL.createObjectURL(
    web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mimetype)),
  );
  return (
    VideoPlayerController.networkUrl(Uri.parse(url)),
    () => web.URL.revokeObjectURL(url),
  );
}
