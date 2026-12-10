// Copies an image to the system clipboard where Loom can: the browser's
// async clipboard on the web. Other platforms have no image clipboard in
// Flutter yet.
export "copy_image_stub.dart"
    if (dart.library.js_interop) "copy_image_web.dart";
