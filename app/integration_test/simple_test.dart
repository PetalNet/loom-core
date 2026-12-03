import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:loom_spike/src/rust/api/loom.dart';
import 'package:loom_spike/src/rust/frb_generated.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async => await RustLib.init());
  testWidgets('Rust restores no session from an empty directory', (tester) async {
    final dir = await Directory.systemTemp.createTemp('loom-restore-');
    addTearDown(() => dir.delete(recursive: true));
    expect(await restoreSession(dataDir: dir.path), isNull);
  });
}
