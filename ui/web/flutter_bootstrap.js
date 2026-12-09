{{flutter_js}}
{{flutter_build_config}}

_flutter.loader.load({
  // Flutter's loader turns wasm off for Firefox ("gecko") by default, so
  // Firefox fell back to dart2js and CanvasKit. Firefox 147 and later run the
  // dart2wasm + skwasm build (the loader still refuses older versions), so
  // allow it here.
  config: {wasmAllowList: {gecko: true}, entrypointBaseUrl: "./"},
  serviceWorkerSettings: {serviceWorkerVersion: {{flutter_service_worker_version}}}
});
