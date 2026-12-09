import "dart:async";

import "../../../../style.dart";
import "verify_sheet.dart";

class VerificationPage extends StatefulWidget {
  const new({super.key, required this.session});
  final LoomSession session;
  @override
  State<VerificationPage> createState() => _VerificationState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<LoomSession>("session", session));
  }
}

class _VerificationState extends State<VerificationPage> {
  late Future<E2eeStatus> status = widget.session.e2EeStatus();
  final keyField = TextEditingController();
  String? error;
  bool busy = false;
  @override
  void dispose() {
    keyField.dispose();
    super.dispose();
  }

  Future<void> recover() async {
    if (busy || keyField.text.trim().isEmpty) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.session.recover(recoveryKey: keyField.text.trim());
      if (mounted) {
        keyField.clear();
        setState(() => status = widget.session.e2EeStatus());
      }
    } on Object {
      if (mounted) {
        setState(
          () => error = "Recovery failed. Check the key and your connection.",
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    appBar: AppBar(title: const Text("Device verification")),
    body: SafeArea(
      child: FutureBuilder(
        future: status,
        builder: (c, s) {
          if (s.hasError) {
            return Center(
              child: TextButton(
                onPressed: () =>
                    setState(() => status = widget.session.e2EeStatus()),
                child: const Text("Status unavailable. Retry"),
              ),
            );
          }
          if (!s.hasData) {
            return const KnotLoader();
          }
          final data = s.requireData;
          final verification = widget.session.verification;
          final live = verification != null;
          final cs = Theme.of(c).colorScheme;
          // Fields inside a tonal card sit one tone up from it.
          InputDecoration field(String hint, {String? errorText}) =>
              InputDecoration(
                hintText: hint,
                errorText: errorText,
                fillColor: cs.surfaceContainerHighest,
              );
          Widget body(List<Widget> children) => Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 12,
              children: children,
            ),
          );
          // stock3: the "before the prompt" header, grouped tonal cards,
          // pill fields and stadium buttons.
          return ListView(
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const SizedBox(height: 12),
              Center(
                child: Container(
                  width: 104,
                  height: 104,
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerHigh,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    data.deviceVerified
                        ? Symbols.verified_user_rounded
                        : Symbols.shield_rounded,
                    size: 48,
                    color: data.deviceVerified ? cs.primary : cs.onSurface,
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Text(
                live
                    ? (data.deviceVerified
                          ? "Device verified"
                          : "Device not verified")
                    : "Preview device",
                textAlign: TextAlign.center,
                style: type(24, FontWeight.w500, cs.onSurface),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(32, 6, 32, 0),
                child: Text(
                  data.deviceVerified
                      ? "Your other sessions trust this one, so it can read "
                            "encrypted chats."
                      : "Verify this session to read your encrypted chats.",
                  textAlign: TextAlign.center,
                  style: type(14, FontWeight.w400, cs.onSurfaceVariant),
                ),
              ),
              SettingsGroup("Encryption", [
                SettingsRow("Device", detail: data.deviceId),
                SettingsRow("Key backup", detail: data.backup),
                SettingsRow("Recovery", detail: data.recovery),
                SettingsRow(
                  "Cross-signing",
                  detail: data.crossSigningComplete ? "Ready" : "Not set up",
                ),
              ]),
              if (live) ...[
                SettingsGroup("Verify this device", [
                  body([
                    FilledButton(
                      style: FilledButton.styleFrom(
                        shape: const StadiumBorder(),
                        minimumSize: const Size(0, 48),
                      ),
                      onPressed: busy
                          ? null
                          : () async {
                              if (await c.showVerification(
                                    verification,
                                  ) &&
                                  mounted) {
                                setState(
                                  () => status = widget.session.e2EeStatus(),
                                );
                              }
                            },
                      child: const Text("Verify with another device"),
                    ),
                    Text(
                      "Sends a request to every device where you're signed "
                      "in. Accept it on any one of them.",
                      style: type(13, FontWeight.w400, cs.onSurfaceVariant),
                    ),
                  ]),
                ]),
                SettingsGroup("Or use your recovery key", [
                  body([
                    TextField(
                      controller: keyField,
                      style: figures,
                      enabled: !busy,
                      obscureText: true,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: field("Recovery key", errorText: error),
                    ),
                    FilledButton(
                      onPressed: busy ? null : recover,
                      child: Text(busy ? "Recovering…" : "Recover keys"),
                    ),
                  ]),
                ]),
              ] else
                const EmptyState(
                  Symbols.cloud_off_rounded,
                  "No encrypted account",
                  "Sign in with a Matrix account to verify this device.",
                ),
            ],
          );
        },
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Future<E2eeStatus>>("status", status))
      ..add(DiagnosticsProperty<TextEditingController>("keyField", keyField))
      ..add(StringProperty("error", error))
      ..add(DiagnosticsProperty<bool>("busy", busy));
  }
}
