import "dart:typed_data";

const bool canCopyImage = false;

Future<void> copyImage(Uint8List bytes) async =>
    throw UnsupportedError("No image clipboard on this platform.");
