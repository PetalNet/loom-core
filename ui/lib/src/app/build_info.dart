// Which build is running (#10). The identity is compiled in, so a stale tab
// or an old APK reports itself, not what the server has since deployed.
import "package:flutter/services.dart" show appBuildName, appBuildNumber;
import "package:flutter_hooks/flutter_hooks.dart";

import "../../style.dart";
import "build_info_stub.dart"
    if (dart.library.js_interop) "build_info_web.dart"
    as platform;

/// The commit this build came from: `--dart-define=GIT_SHA=…`, which
/// tool/build_web.sh and tool/build_apk.sh pass. Empty in other builds.
const gitSha = String.fromEnvironment("GIT_SHA");

/// The running build as Settings › About shows it and the console logs it:
/// version, build number and short commit, such as "0.1.812 (812) · a04721d".
String get buildLabel {
  const number = appBuildNumber == null ? "" : " ($appBuildNumber)";
  final commit = gitSha.isEmpty ? "local build" : gitSha.substring(0, 7);
  return "${appBuildName ?? "dev"}$number · $commit";
}

/// On the web, a small tonal bar at the top of the inbox once the site has
/// deployed a commit other than this build's (`/version.json`), with a
/// Reload button. Nothing on Android or in builds without [gitSha].
class NewVersionBar extends HookWidget {
  const new({super.key});

  @override
  Widget build(BuildContext c) {
    final stream = useMemoized(
      () => gitSha.isEmpty
          ? const Stream<bool>.empty()
          : platform.deployedChanged(gitSha),
    );
    final changed = useStream(stream).data ?? false;
    if (!changed) return const SizedBox.shrink();
    final s = Theme.of(c).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: s.secondaryContainer,
        shape: const StadiumBorder(),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
          child: Row(
            spacing: 10,
            children: [
              Icon(
                Symbols.upgrade_rounded,
                size: 20,
                color: s.onSecondaryContainer,
              ),
              Expanded(
                child: Text(
                  "New version of Loom",
                  style: type(14, FontWeight.w500, s.onSecondaryContainer),
                ),
              ),
              const TextButton(
                onPressed: platform.reload,
                child: Text("Reload"),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
