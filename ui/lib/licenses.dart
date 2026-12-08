import "dart:convert";

import "package:flutter/foundation.dart";
import "package:flutter/services.dart";

/// Adds what Flutter's own list leaves out to the licences screen (#113):
/// the Rust crates in the core (assets/licenses/rust.json, written by
/// tool/rust_licenses.py) and the fonts and code bundled as assets.
void registerLicenses() {
  LicenseRegistry.addLicense(() async* {
    for (final (packages, files) in const [
      (["Schibsted Grotesk"], ["assets/SchibstedGrotesk-OFL.txt"]),
      (["IBM Plex Mono"], ["assets/IBMPlexMono-OFL.txt"]),
      (["Noto Color Emoji"], ["assets/NotoColorEmoji-OFL.txt"]),
      (["gemoji"], ["third_party/gemoji/LICENSE"]),
      (
        ["OpenBubbles"],
        ["third_party/openbubbles/LICENSE", "third_party/openbubbles/NOTICE"],
      ),
    ]) {
      for (final f in files) {
        yield LicenseEntryWithLineBreaks(
          packages,
          await rootBundle.loadString(f),
        );
      }
    }
    final rust = jsonDecode(
      await rootBundle.loadString("assets/licenses/rust.json"),
    ) as Map<String, Object?>;
    final texts = (rust["texts"]! as List).cast<String>();
    for (final crate in rust["crates"]! as List) {
      final [name as String, version as String, spdx as String, uses as List] =
          crate as List;
      final package = ["$name $version (Rust)"];
      if (uses.isEmpty) {
        yield LicenseEntryWithLineBreaks(
          package,
          "Licensed under $spdx. See https://spdx.org/licenses/",
        );
      }
      for (final i in uses) {
        yield LicenseEntryWithLineBreaks(package, texts[i as int]);
      }
    }
  });
}
