import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "live.dart";
import "mock.dart" show beeperLogin, beeperRequestCode;
import "providers.dart";
import "style.dart";

class SettingsPage extends ConsumerWidget {
  const new({super.key, required this.session});
  final LoomSession session;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final prefs = ref.watch(preferencesProvider);
    final actions = ref.read(preferencesProvider.notifier);
    return Scaffold(
      appBar: AppBar(title: const Text("Settings"), centerTitle: true),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            const Section("Account"),
            ListTile(
              leading: const CircleAvatar(child: Icon(Symbols.person_rounded)),
              title: Text(
                session is LiveSession
                    ? session.userId().split(":").first
                    : "Avery Lane",
              ),
              subtitle: Text(session.userId()),
            ),
            ListTile(
              leading: const Icon(Symbols.verified_user_rounded),
              title: const Text("Device verification"),
              subtitle: const Text("Device, key backup and recovery"),
              trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
              onTap: () => go<void>(c, VerificationPage(session: session)),
            ),
            if (session is! LiveSession)
              ListTile(
                leading: const Icon(Symbols.login_rounded),
                title: const Text("Preview sign-in"),
                subtitle: const Text("Beeper email code"),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () async {
                  final s = await go<LoomSession>(c, const LoginPage());
                  if (s != null && c.mounted) {
                    ref.read(accountProvider.notifier).replace(s);
                  }
                },
              ),
            const Section("Preferences"),
            SwitchListTile(
              secondary: const Icon(Symbols.dark_mode_rounded),
              title: const Text("Dark appearance"),
              value: prefs.night,
              onChanged: (v) => actions.themeMode(night: v),
            ),
            SwitchListTile(
              secondary: const Icon(Symbols.vibration_rounded),
              title: const Text("Haptic feedback"),
              value: prefs.haptics,
              onChanged: (v) {
                actions
                  ..tactile(haptics: v)
                  ..tick();
              },
            ),
            Section(session is LiveSession ? "Networks" : "Preview networks"),
            for (final n
                in session is LiveSession ? [Network.matrix] : Network.values)
              ListTile(
                leading: Mark(n, size: 32),
                title: Text(n.label),
                trailing: const Icon(Symbols.chevron_right_rounded, size: 20),
                onTap: () => go<void>(c, NetworkPage(n)),
              ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                session is LiveSession
                    ? "Loom for Android"
                    : "Loom  /  UI preview",
                style: type(12, FontWeight.w500, muted(c)),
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
    Widget option(NetworkOption key, String title, {String? detail}) =>
        SwitchListTile(
          title: Text(title),
          subtitle: detail == null ? null : Text(detail),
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
            const Section("Inbox"),
            option(NetworkOption.inAll, "Show in All Chats"),
            option(NetworkOption.icon, "Show network icon"),
            option(NetworkOption.colour, "Colour network icon"),
            if (network == Network.discord)
              option(
                NetworkOption.servers,
                "Show servers",
                detail: "Include the server name in channel previews.",
              ),
            const Section("Alerts"),
            option(
              NetworkOption.notifications,
              "Notifications",
              detail:
                  "Saved on this device. Push delivery is not connected yet.",
            ),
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
  final deviceField = TextEditingController();
  String? flow;
  String? verificationError;
  VerificationSnapshot? comparison;
  Future<void> verify([VerificationAction? action]) async {
    if (busy) return;
    setState(() {
      busy = true;
      verificationError = null;
    });
    final handle = (widget.session as LiveSession).handle;
    try {
      flow ??= await handle.requestDeviceVerification(
        deviceId: deviceField.text.trim(),
      );
      if (action != null) {
        await handle.verificationAction(flowId: flow!, action: action);
      }
      final next = await handle.verificationState(flowId: flow!);
      if (mounted) {
        setState(() {
          comparison = next;
          if (next.state == "done") status = widget.session.e2EeStatus();
        });
      }
    } on Object {
      if (mounted) {
        setState(
          () => verificationError = "Could not update verification. Check the device ID and connection.",
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String? error;
  bool busy = false;
  @override
  void dispose() {
    keyField.dispose();
    deviceField.dispose();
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
            return const Center(child: CircularProgressIndicator());
          }
          final data = s.requireData;
          final live = widget.session is LiveSession;
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Icon(
                data.deviceVerified
                    ? Symbols.verified_user_rounded
                    : Symbols.shield_rounded,
                size: 64,
              ),
              const SizedBox(height: 16),
              Text(
                live
                    ? (data.deviceVerified
                          ? "Device verified"
                          : "Device not verified")
                    : "Preview device",
                textAlign: TextAlign.center,
                style: type(24, FontWeight.w600),
              ),
              const Section("Encryption"),
              for (final row in [
                ("Device", data.deviceId),
                ("Key backup", data.backup),
                ("Recovery", data.recovery),
              ])
                ListTile(
                  title: Text(row.$1),
                  subtitle: Text(
                    row.$2,
                    style: row.$1 == "Device" ? figures : null,
                  ),
                ),
              if (live) ...[
                const Section("Verify with another device"),
                if (flow == null)
                  TextField(
                    controller: deviceField,
                    style: figures,
                    enabled: !busy,
                    autocorrect: false,
                    decoration: const InputDecoration(
                      labelText: "Other device ID",
                    ),
                  ),
                if (verificationError != null) Text(verificationError!),
                if (flow == null)
                  TextButton(
                    onPressed: busy ? null : verify,
                    child: const Text("Request verification"),
                  )
                else ...[
                  Text('Verification: ${comparison?.state ?? "requested"}'),
                  if (comparison?.decimals case final numbers?
                      when numbers.length == 3) ...[
                    const Text(
                      "Compare all three numbers on the other device.",
                    ),
                    SelectableText(
                      numbers.join("   "),
                      style: type(24).merge(figures),
                    ),
                    FilledButton(
                      onPressed: busy
                          ? null
                          : () => verify(VerificationAction.confirmMatch),
                      child: const Text("All three match"),
                    ),
                  ],
                  if (comparison?.state == "ready")
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => verify(VerificationAction.start),
                      child: const Text("Start comparison"),
                    ),
                  if (comparison?.state == "sas" &&
                      comparison?.decimals == null)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => verify(VerificationAction.acceptSas),
                      child: const Text("Accept comparison"),
                    ),
                  if (!["cancelled", "done"].contains(comparison?.state)) ...[
                    TextButton(
                      onPressed: busy ? null : verify,
                      child: const Text("Refresh status"),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => verify(VerificationAction.cancel),
                      child: const Text("Cancel verification"),
                    ),
                  ] else
                    TextButton(
                      onPressed: () => setState(() {
                        flow = null;
                        comparison = null;
                      }),
                      child: const Text("Verify another device"),
                    ),
                ],
                const Section("Recover encrypted history"),
                TextField(
                  controller: keyField,
                  style: figures,
                  enabled: !busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: "Recovery key",
                    errorText: error,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: busy ? null : recover,
                  child: Text(busy ? "Recovering…" : "Recover keys"),
                ),
              ] else
                const Text(
                  "No encrypted account is connected in offline preview.",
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
      ..add(
        DiagnosticsProperty<TextEditingController>("keyField", keyField),
      )
      ..add(
        DiagnosticsProperty<TextEditingController>("deviceField", deviceField),
      )
      ..add(StringProperty("flow", flow))
      ..add(StringProperty("verificationError", verificationError))
      ..add(
        DiagnosticsProperty<VerificationSnapshot?>("comparison", comparison),
      )
      ..add(StringProperty("error", error))
      ..add(DiagnosticsProperty<bool>("busy", busy));
  }
}

/// Sign-in. Live: Matrix password on any homeserver (the default, and the
/// only one that works in a browser) or Beeper's emailed code. Preview: the
/// Beeper code screen with the fixed code 123456, no email sent.
class LoginPage extends HookWidget {
  const new({
    super.key,
    this.live = false,
    this.initialError,
    this.onSession,
    this.onPreview,
  });
  final bool live;
  final String? initialError;
  final ValueChanged<LoomSession>? onSession;
  final VoidCallback? onPreview;

  static const homeserver = "https://mx.petalcat.dev";

  @override
  Widget build(BuildContext c) {
    final beeper = useState(!live);
    final server = useTextEditingController(text: homeserver);
    final user = useTextEditingController();
    final password = useTextEditingController();
    final email = useTextEditingController();
    final code = useTextEditingController();
    final request = useState<String?>(null);
    final error = useState<String?>(null);
    final busy = useState(false);
    final verify = beeper.value && request.value != null;

    void done(LoomSession session) {
      if (!c.mounted) return;
      if (onSession case final onSession?) {
        onSession(session);
      } else {
        Navigator.pop(c, session);
      }
    }

    Future<void> proceed() async {
      if (busy.value) return;
      error.value = null;
      busy.value = true;
      try {
        if (!beeper.value) {
          if (user.text.trim().isEmpty || password.text.isEmpty) {
            throw const FormatException("Enter your username and password.");
          }
          done(
            await LiveSession.password(
              homeserver: server.text.trim(),
              user: user.text.trim(),
              password: password.text,
            ),
          );
        } else if (request.value == null) {
          if (!RegExp(
            r"^[^@\s]+@[^@\s]+\.[^@\s]+$",
          ).hasMatch(email.text.trim())) {
            throw const FormatException("Enter an email address.");
          }
          final id = live
              ? await LiveSession.requestCode(email.text.trim())
              : await beeperRequestCode(email: email.text.trim());
          if (c.mounted) {
            FocusScope.of(c).unfocus();
            request.value = id;
          }
        } else {
          done(
            live
                ? await LiveSession.login(request.value!, code.text.trim())
                : await beeperLogin(
                    dataDir: "preview",
                    request: request.value!,
                    code: code.text,
                  ),
          );
        }
      } on FormatException catch (e) {
        if (c.mounted) error.value = e.message;
      } on Object catch (e) {
        debugPrint("sign-in failed: $e");
        if (c.mounted) {
          error.value = !beeper.value
              ? "Could not sign in: ${e.toString().split("\n").first}"
              : request.value == null
              ? "Could not request a code. Check your connection."
              : "Could not sign in. Check the code and try again.";
        }
      } finally {
        if (c.mounted) busy.value = false;
      }
    }

    Widget field(
      String label,
      TextEditingController controller, {
      String? hint,
      bool secret = false,
      bool last = false,
      TextInputType? keyboard,
      List<TextInputFormatter>? formatters,
      Iterable<String>? autofill,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: type(14, FontWeight.w600)),
          const SizedBox(height: 8),
          TextField(
            controller: controller,
            obscureText: secret,
            autocorrect: false,
            keyboardType: keyboard,
            inputFormatters: formatters,
            autofillHints: autofill,
            textInputAction: last ? TextInputAction.done : TextInputAction.next,
            onSubmitted: last ? (_) => proceed() : null,
            decoration: InputDecoration(
              hintText: hint,
              errorText: last ? error.value : null,
            ),
          ),
        ],
      ),
    );

    return Scaffold(
      appBar: AppBar(title: const Brand()),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AutofillGroup(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(24, 34, 24, 24),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Icon(
                      verify
                          ? Symbols.mark_email_read_rounded
                          : beeper.value
                          ? Symbols.mail_rounded
                          : Symbols.key_rounded,
                      size: 40,
                    ),
                  ),
                  const SizedBox(height: 32),
                  Text(
                    verify ? "Enter your code" : "Sign in to Loom",
                    style: type(36, FontWeight.w500),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    verify
                        ? "${live ? "Code sent to" : "Preview code for"} ${email.text.trim()}"
                        : beeper.value
                        ? "Continue with your Beeper email address."
                        : "Use your Matrix account.",
                    style: type(16, FontWeight.w400, muted(c)),
                  ),
                  const SizedBox(height: 32),
                  if (!beeper.value) ...[
                    field(
                      "Homeserver",
                      server,
                      hint: homeserver,
                      keyboard: TextInputType.url,
                      autofill: const [AutofillHints.url],
                    ),
                    field(
                      "Username",
                      user,
                      hint: "you or @you:mx.petalcat.dev",
                      autofill: const [AutofillHints.username],
                    ),
                    field(
                      "Password",
                      password,
                      secret: true,
                      last: true,
                      autofill: const [AutofillHints.password],
                    ),
                  ] else if (verify)
                    field(
                      "Six-digit code",
                      code,
                      hint: "000000",
                      last: true,
                      keyboard: TextInputType.number,
                      formatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(6),
                      ],
                      autofill: const [AutofillHints.oneTimeCode],
                    )
                  else
                    field(
                      "Email address",
                      email,
                      hint: "you@example.org",
                      last: true,
                      keyboard: TextInputType.emailAddress,
                      autofill: const [AutofillHints.email],
                    ),
                  FilledButton(
                    onPressed: busy.value ? null : proceed,
                    style: FilledButton.styleFrom(
                      backgroundColor: blue,
                      foregroundColor: Colors.white,
                      minimumSize: const Size(0, 50),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(4),
                      ),
                    ),
                    child: Text(
                      busy.value
                          ? "Signing in…"
                          : verify || !beeper.value
                          ? "Open inbox"
                          : "Continue",
                    ),
                  ),
                  if (verify)
                    TextButton(
                      onPressed: () {
                        request.value = null;
                        error.value = null;
                        code.clear();
                      },
                      child: const Text("Change email"),
                    ),
                  if (live && !kIsWeb)
                    TextButton(
                      onPressed: busy.value
                          ? null
                          : () {
                              beeper.value = !beeper.value;
                              error.value = null;
                            },
                      child: Text(
                        beeper.value
                            ? "Use a Matrix password instead"
                            : "Use a Beeper email instead",
                      ),
                    ),
                  const SizedBox(height: 20),
                  if (initialError case final message?) Text(message),
                  if (onPreview case final onPreview?)
                    TextButton(
                      onPressed: busy.value ? null : onPreview,
                      child: const Text("Explore offline preview"),
                    ),
                  if (!live)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Symbols.science_rounded,
                          size: 16,
                          color: muted(c),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            verify
                                ? "Use 123456 in this preview."
                                : "UI preview. No email will be sent.",
                            style: type(13, FontWeight.w400, muted(c)),
                          ),
                        ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("live", live))
      ..add(StringProperty("initialError", initialError))
      ..add(
        ObjectFlagProperty<ValueChanged<LoomSession>?>.has(
          "onSession",
          onSession,
        ),
      )
      ..add(
        ObjectFlagProperty<VoidCallback?>.has("onPreview", onPreview),
      );
  }
}
