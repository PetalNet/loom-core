import "dart:js_interop";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:flutter/painting.dart" show decodeImageFromList;
import "package:web/web.dart" as web;

const bool canCopyImage = true;

/// Browsers only accept PNG on the clipboard, so the photo is re-encoded.
Future<void> copyImage(Uint8List bytes) async {
  final image = await decodeImageFromList(bytes);
  final png = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final blob = web.Blob(
    [png!.buffer.asUint8List().toJS].toJS,
    web.BlobPropertyBag(type: "image/png"),
  );
  await web.window.navigator.clipboard
      .write(
        [
          web.ClipboardItem({"image/png": blob}.jsify()! as JSObject),
        ].toJS,
      )
      .toDart;
}
