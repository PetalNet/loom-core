import 'dart:js_interop';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated_web.dart'
    show ExternalLibrary;

import 'rust/frb_generated.dart';

@JS('loomLoadCore')
external JSPromise<JSAny?> _loadCore(JSString root);

Future<void> initLoomBridge() async {
  const revision = String.fromEnvironment('LOOM_CORE_REV');
  const prefix = revision == '' ? 'pkg' : 'pkg/$revision';
  const root = '$prefix/rust_lib_loom_spike';
  await _loadCore(root.toJS).toDart;
  await RustLib.init(externalLibrary: const ExternalLibrary(debugInfo: root));
}
