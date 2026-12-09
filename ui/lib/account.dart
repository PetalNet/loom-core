import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "build_info.dart";
import "photo.dart";
import "providers.dart";
import "src/features/auth/presentation/login_page.dart";
import "src/features/verification/presentation/verification_page.dart";
import "style.dart";
import "web_notify.dart";

// Moved to src/features/auth/presentation/login_page.dart and src/features/verification/presentation/verification_page.dart; #296 step 10.27 deletes this shim.
export "src/features/auth/presentation/login_page.dart";
export "src/features/verification/presentation/verification_page.dart";

class SettingsPage extends ConsumerWidget {
  const new({super.key, required this.session});
  final LoomSession session;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final preview = ref.watch(offlinePreviewProvider);
    final prefs = ref.watch(preferencesProvider);
    final actions = ref.read(preferencesProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text("Settings"), centerTitle: true),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 8),
          children: [
            SettingsGroup("Account", [
              SettingsRow(
                !preview
                    ? session.userId().split(":").first
                    : "Avery Lane",
                detail: session.userId(),
                leading: AccountPhoto(session: session, size: 36),
              ),
              SettingsRow(
                "Device verification",
                detail: "Device, key backup and recovery",
                onTap: () => c.openPage<void>(VerificationPage(session: session)),
              ),
              if (preview)
                SettingsRow(
                  "Preview sign-in",
                  detail: "Beeper email code",
                  onTap: () async {
                    final s = await c.openPage<LoomSession>(const LoginPage());
                    if (s != null && c.mounted) {
                      ref.read(accountProvider.notifier).replace(s);
                    }
                  },
                ),
            ]),
            SettingsGroup("Preferences", [
              SettingsRow(
                "Dark appearance",
                value: prefs.night,
                onChanged: (v) => actions.themeMode(night: v),
              ),
              SettingsRow(
                "Haptic feedback",
                value: prefs.haptics,
                onChanged: (v) {
                  actions
                    ..tactile(haptics: v)
                    ..tick();
                },
              ),
              // #95: the browser asks only when the user turns this on.
              if (kIsWeb && !preview)
                if (notifyPermission() case final permission?) ...[
                  SettingsRow(
                    "Notifications",
                    detail: permission == "denied"
                        ? "Blocked in this browser's site settings"
                        : "New messages while Loom is in the background",
                    value:
                        permission != "denied" &&
                        ref.watch(webNotificationsProvider),
                    onChanged: permission == "denied"
                        ? null
                        : (v) async {
                            final notify = ref.read(
                              webNotificationsProvider.notifier,
                            );
                            if (!v) return await notify.change(enabled: false);
                            final now = await requestNotifyPermission();
                            await notify.change(enabled: now == "granted");
                          },
                  ),
                  if (permission == "granted" &&
                      ref.watch(webNotificationsProvider))
                    const _TestNotice(),
                ],
            ]),
            SettingsGroup(
              !preview ? "Networks" : "Preview networks",
              [
                for (final n
                    in !preview
                        ? [Network.matrix]
                        : Network.values)
                  SettingsRow(
                    n.label,
                    leading: Mark(n, size: 28),
                    onTap: () => c.openPage<void>(NetworkPage(n)),
                  ),
              ],
            ),
            SettingsGroup("About", [
              SettingsRow("Version", detail: buildLabel),
              SettingsRow(
                "Open-source licenses",
                detail: "Flutter packages, Rust crates and fonts in Loom",
                onTap: () =>
                    showLicensePage(context: c, applicationName: "Loom"),
              ),
            ]),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                !preview
                    ? (kIsWeb ? "Loom for web" : "Loom for Android")
                    : "Loom  /  UI preview",
                style: type(12, FontWeight.w500, c.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}

class NetworkPage extends ConsumerWidget {
  const new(this.network, {super.key});
  final Network network;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final options = ref.watch(networkOptionsProvider(network));
    // The same rounded cards as Settings, so hover follows their corners
    // (#53).
    Widget option(NetworkOption key, String title, {String? detail}) =>
        SettingsRow(
          title,
          detail: detail,
          value: options.contains(key),
          onChanged: (v) => ref
              .read(networkOptionsProvider(network).notifier)
              .change(key, enabled: v),
        );
    return Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  Mark(network, size: 44),
                  const SizedBox(width: 14),
                  Text(network.label, style: type(32, FontWeight.w500)),
                ],
              ),
            ),
            SettingsGroup("Inbox", [
              option(NetworkOption.inAll, "Show in All Chats"),
              option(NetworkOption.icon, "Show network icon"),
              option(NetworkOption.colour, "Colour network icon"),
              if (network == Network.discord || network == Network.slack)
                option(
                  NetworkOption.servers,
                  "Show servers",
                  detail: "Include the server name in channel previews.",
                ),
            ]),
            SettingsGroup("Alerts", [
              option(
                NetworkOption.notifications,
                "Notifications",
                detail:
                    "Saved on this device. Push delivery is not connected yet.",
              ),
            ]),
          ],
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(EnumProperty<Network>("network", network));
  }
}

/// Shows a notification on demand, so a tester can tell the browser and the
/// system apart from Loom when messages arrive quietly.
class _TestNotice extends HookWidget {
  const new();

  @override
  Widget build(BuildContext c) {
    final result = useState<String?>(null);
    return SettingsRow(
      "Send a test notification",
      detail: result.value ?? "Shows one now, even with Loom in front",
      onTap: () => result.value = switch (showNotice(
        title: "Loom",
        body: "Test notification",
        room: "loom-test",
        onClick: () {},
      )) {
        null =>
          "Sent. Nothing appeared? Check notifications for this browser in "
              "your system settings",
        final why => "Not shown: $why",
      },
    );
  }
}
