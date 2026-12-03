// Plays downloaded (and decrypted) video bytes: a Blob URL in the browser,
// a temporary file elsewhere. Matrix media needs auth and may be
// encrypted, so the player never fetches the mxc URL itself.
export "video_info.dart";
export "video_source_io.dart"
    if (dart.library.js_interop) "video_source_web.dart";
