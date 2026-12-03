import "dart:io";
import "dart:typed_data";

import "package:video_player/video_player.dart";

/// A controller over [bytes] through a temporary file, and a callback that
/// deletes it.
(VideoPlayerController, void Function()) videoFromBytes(
  Uint8List bytes,
  String mimetype,
  String name,
) {
  final dir = Directory.systemTemp.createTempSync("loom-video");
  final file = File("${dir.path}/${name.replaceAll(RegExp(r"[/\\]"), "_")}")
    ..writeAsBytesSync(bytes);
  return (
    VideoPlayerController.file(file),
    () => dir.deleteSync(recursive: true),
  );
}
