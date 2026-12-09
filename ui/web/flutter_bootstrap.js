{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  // Flutter's loader turns wasm off for Firefox ("gecko") by default, so
  // Firefox fell back to dart2js and CanvasKit. Firefox 147 and later run the
  // dart2wasm + skwasm build (the loader still refuses older versions), so
  // allow it here.
  // No serviceWorkerSettings: Flutter's service worker is deprecated, and the
  // flutter_service_worker.js it builds is a stub that unregisters itself.
  config: {wasmAllowList: {gecko: true}, entrypointBaseUrl: "./"},
});
