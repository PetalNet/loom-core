import "dart:async";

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
          padding: const EdgeInsets.only(bottom: 8),
          children: [
            SettingsGroup("Account", [
              SettingsRow(
                session is LiveSession
                    ? session.userId().split(":").first
                    : "Avery Lane",
                detail: session.userId(),
                leading: CircleAvatar(
                  radius: 18,
                  backgroundColor: Theme.of(c).colorScheme.primaryContainer,
                  child: const Icon(Symbols.person_rounded, size: 20),
                ),
              ),
              SettingsRow(
                "Device verification",
                detail: "Device, key backup and recovery",
                onTap: () => go<void>(c, VerificationPage(session: session)),
              ),
              if (session is! LiveSession)
                SettingsRow(
                  "Preview sign-in",
                  detail: "Beeper email code",
                  onTap: () async {
                    final s = await go<LoomSession>(c, const LoginPage());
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
            ]),
            SettingsGroup(
              session is LiveSession ? "Networks" : "Preview networks",
              [
                for (final n
                    in session is LiveSession
                        ? [Network.matrix]
                        : Network.values)
                  SettingsRow(
                    n.label,
                    leading: Mark(n, size: 28),
                    onTap: () => go<void>(c, NetworkPage(n)),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                session is LiveSession
                    ? (kIsWeb ? "Loom for web" : "Loom for Android")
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
            return const KnotLoader();
          }
          final data = s.requireData;
          final live = widget.session is LiveSession;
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
              ]),
              if (live) ...[
                SettingsGroup("Verify with another device", [
                  body([
                    if (flow == null) ...[
                      TextField(
                        controller: deviceField,
                        style: figures,
                        enabled: !busy,
                        autocorrect: false,
                        decoration: field(
                          "Other device ID",
                          errorText: verificationError,
                        ),
                      ),
                      FilledButton.tonal(
                        onPressed: busy ? null : verify,
                        child: const Text("Request verification"),
                      ),
                    ] else ...[
                      Text(
                        'Verification: ${comparison?.state ?? "requested"}',
                        style: type(15, FontWeight.w500, cs.onSurface),
                      ),
                      if (verificationError != null)
                        Text(
                          verificationError!,
                          style: type(13, FontWeight.w400, cs.error),
                        ),
                      if (comparison?.decimals case final numbers?
                          when numbers.length == 3) ...[
                        Text(
                          "Compare all three numbers on the other device.",
                          style: type(14, FontWeight.w400, cs.onSurfaceVariant),
                        ),
                        SelectableText(
                          numbers.join("   "),
                          textAlign: TextAlign.center,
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
                        FilledButton.tonal(
                          onPressed: busy
                              ? null
                              : () => verify(VerificationAction.start),
                          child: const Text("Start comparison"),
                        ),
                      if (comparison?.state == "sas" &&
                          comparison?.decimals == null)
                        FilledButton.tonal(
                          onPressed: busy
                              ? null
                              : () => verify(VerificationAction.acceptSas),
                          child: const Text("Accept comparison"),
                        ),
                      if (!["cancelled", "done"].contains(comparison?.state))
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            TextButton(
                              onPressed: busy ? null : verify,
                              child: const Text("Refresh"),
                            ),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => verify(VerificationAction.cancel),
                              child: const Text("Cancel"),
                            ),
                          ],
                        )
                      else
                        FilledButton.tonal(
                          onPressed: () => setState(() {
                            flow = null;
                            comparison = null;
                          }),
                          child: const Text("Verify another device"),
                        ),
                    ],
                  ]),
                ]),
                SettingsGroup("Recover encrypted history", [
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

/// The sign-in steps that can fail, each with its own fallback text.
enum SignInStep { password, requestCode, code }

/// Short text for a failed sign-in, in the composer-error style. The core's
/// error (anyhow chains, HTTP bodies) never reaches the screen; it goes to
/// the debug log instead.
String signInError(Object e, SignInStep step) {
  final s = e.toString().toLowerCase();
  bool any(List<String> words) => words.any(s.contains);
  if (any(["m_forbidden", "invalid username or password"])) {
    return step == SignInStep.code ? "Wrong or expired code" : "Wrong password";
  }
  if (s.contains("m_user_deactivated")) return "This account is deactivated";
  if (any(["m_limit_exceeded", "429"])) {
    return "Too many tries. Wait a minute and try again.";
  }
  if (any(["m_unrecognized", "unknown login type", "unsupported login"])) {
    return "This server needs a different sign-in";
  }
  if (s.contains("no homeserver")) {
    return "Enter your full Matrix ID, like @you:example.org";
  }
  if (any([
    "discovery",
    "login flows",
    "error sending request",
    "failed to fetch",
    "networkerror",
    "dns",
    "connect",
    "timed out",
    "timeout",
    "invalid server name",
    "well-known",
    "builder error",
  ])) {
    return "Can't reach that server";
  }
  return switch (step) {
    SignInStep.code when s.contains("http 4") => "Wrong or expired code",
    SignInStep.requestCode => "Couldn't send a code. Try again.",
    _ => "Couldn't sign in. Try again.",
  };
}

/// Sign-in. Live: a full Matrix ID finds its homeserver through
/// `.well-known` and its login flows; Beeper accounts sign in with Beeper's
/// emailed code (as Beeper's own clients do), other servers with a password.
/// Preview: the Beeper code screen with the fixed code 123456, no email sent.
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

  @override
  Widget build(BuildContext c) {
    final beeper = useState(!live);
    final server = useTextEditingController();
    final user = useTextEditingController();
    final password = useTextEditingController();
    final email = useTextEditingController();
    final code = useTextEditingController();
    final request = useState<String?>(null);
    final error = useState<String?>(null);
    final busy = useState(false);
    final note = useState<String?>(null);
    final verify = beeper.value && request.value != null;

    /// Looks up the server behind the typed account. A full Matrix ID
    /// overrides the homeserver field. While typing ([auto]), Beeper
    /// switches to its email code; a password the user chose stays.
    Future<bool> discover({bool auto = false}) async {
      final found = await LiveSession.discover(
        user: user.text,
        homeserver: server.text,
      );
      if (!c.mounted) return false;
      server.text = found.homeserver.replaceFirst(RegExp(r"/$"), "");
      if (auto && found.beeper && !beeper.value) {
        beeper.value = true;
        note.value = "Beeper accounts sign in with a code sent to your email.";
        return false;
      }
      if (!found.password) {
        throw const FormatException("This server needs a different sign-in");
      }
      return true;
    }

    // Typing a full Matrix ID fills in the homeserver after a short pause.
    final typed = useValueListenable(user).text.trim();
    useEffect(() {
      if (!live || !RegExp(r"^@[^:\s]+:[^\s]+\.[^\s]+$").hasMatch(typed)) {
        return null;
      }
      final t = Timer(const Duration(milliseconds: 600), () async {
        try {
          await discover(auto: true);
        } on Object catch (e) {
          debugPrint("discovery failed: $e");
        }
      });
      return t.cancel;
    }, [typed]);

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
      final step = !beeper.value
          ? SignInStep.password
          : request.value == null
          ? SignInStep.requestCode
          : SignInStep.code;
      try {
        if (!beeper.value) {
          if (user.text.trim().isEmpty || password.text.isEmpty) {
            throw const FormatException("Enter your username and password.");
          }
          if (!await discover()) return;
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
        if (c.mounted) error.value = signInError(e, step);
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
            decoration: InputDecoration(hintText: hint),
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
                      "Matrix ID",
                      user,
                      hint: "@you:example.org",
                      autofill: const [AutofillHints.username],
                    ),
                    field(
                      "Homeserver",
                      server,
                      hint: "Found from your Matrix ID",
                      keyboard: TextInputType.url,
                      autofill: const [AutofillHints.url],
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
                  if (error.value case final message?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Row(
                        spacing: 6,
                        children: [
                          Icon(
                            Symbols.error_rounded,
                            size: 16,
                            color: Theme.of(c).colorScheme.error,
                          ),
                          Flexible(
                            child: Text(
                              message,
                              style: type(
                                13,
                                FontWeight.w500,
                                Theme.of(c).colorScheme.error,
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  else if (beeper.value && note.value != null && !verify)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        note.value!,
                        style: type(13, FontWeight.w400, muted(c)),
                      ),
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
                  if (live && !verify)
                    TextButton(
                      onPressed: busy.value
                          ? null
                          : () {
                              beeper.value = !beeper.value;
                              error.value = null;
                              note.value = null;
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
