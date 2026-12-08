import "package:checks/checks.dart";
import "package:flutter/foundation.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/licenses.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test("the licences list has the Rust crates and bundled fonts", () async {
    registerLicenses();
    final packages = <String>{};
    final texts = <String, String>{};
    await for (final l in LicenseRegistry.licenses) {
      for (final p in l.packages) {
        packages.add(p);
        texts[p] = l.paragraphs.map((p) => p.text).join("\n");
      }
    }
    final sdk = packages.firstWhere((p) => p.startsWith("matrix-sdk "));
    check(sdk).endsWith("(Rust)");
    // matrix-sdk ships no licence file; it gets Apache-2.0's full text.
    check(texts[sdk]).isNotNull().contains("Apache License");
    check(packages).contains("Schibsted Grotesk");
  });
}
