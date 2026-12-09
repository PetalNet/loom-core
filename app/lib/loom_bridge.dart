import "src/init_native.dart" if (dart.library.js_interop) "src/init_web.dart";
import "src/rust/frb_generated.dart";

Future<void> initLoomBridge() async =>
    await RustLib.init(externalLibrary: await loadLoomLibrary());
