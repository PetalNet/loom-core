import 'package:flutter/services.dart';

import 'main.dart' show Preferences;
import 'mock.dart' show beeperRequestCode, beeperLogin;
import 'style.dart';

class SettingsPage extends StatelessWidget {
  final Preferences prefs;
  final LoomSession session;
  final ValueChanged<LoomSession> onLogin;
  const SettingsPage({
    super.key,
    required this.prefs,
    required this.session,
    required this.onLogin,
  });
  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: prefs,
    builder: (c, _) => Scaffold(
      appBar: AppBar(),
      body: SafeArea(
        top: false,
        child: ListView(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: Text('Settings', style: type(38, FontWeight.w500)),
            ),
            const Section('Account'),
            ListTile(
              leading: const CircleAvatar(child: Icon(LucideIcons.userRound)),
              title: const Text('Avery Lane'),
              subtitle: Text(session.userId()),
            ),
            ListTile(
              leading: const Icon(LucideIcons.logIn),
              title: const Text('Preview sign-in'),
              subtitle: const Text('Beeper email code'),
              trailing: const Icon(LucideIcons.chevronRight, size: 18),
              onTap: () async {
                final s = await go<LoomSession>(c, const LoginPage());
                if (s != null && c.mounted) {
                  onLogin(s);
                  Navigator.pop(c);
                }
              },
            ),
            const Section('Preferences'),
            SwitchListTile(
              secondary: const Icon(LucideIcons.moon),
              title: const Text('Dark appearance'),
              value: prefs.night,
              onChanged: prefs.themeMode,
            ),
            SwitchListTile(
              secondary: const Icon(LucideIcons.vibrate),
              title: const Text('Haptic feedback'),
              value: prefs.haptics,
              onChanged: (v) {
                prefs.tactile(v);
                prefs.tick();
              },
            ),
            const Section('Preview networks', detail: '3'),
            for (final n in Network.values)
              ListTile(
                leading: Mark(n, size: 32),
                title: Text(n.label),
                trailing: Text(
                  'Demo',
                  style: type(13, FontWeight.w400, muted(c)),
                ),
              ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'Loom  /  UI preview',
                style: type(12, FontWeight.w500, muted(c)),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  final email = TextEditingController(), code = TextEditingController();
  String? request, error;
  bool busy = false;
  @override
  void dispose() {
    email.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> proceed() async {
    if (busy) return;
    setState(() {
      error = null;
      busy = true;
    });
    try {
      if (request == null) {
        if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$')
            .hasMatch(email.text.trim())) {
          throw const FormatException('Enter an email address.');
        }
        final id = await beeperRequestCode(email: email.text.trim());
        if (mounted) {
          FocusScope.of(context).unfocus();
          setState(() => request = id);
        }
      } else {
        final session = await beeperLogin(
          dataDir: 'preview',
          request: request!,
          code: code.text,
        );
        if (mounted) Navigator.pop(context, session);
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext c) {
    final verify = request != null;
    return Scaffold(
      appBar: AppBar(title: const Brand()),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(24, 34, 24, 24),
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: CustomPaint(
                  size: const Size(80, 80),
                  painter: Print(
                    verify ? 1 : 0,
                    const Color(0xff1e386c),
                    const Color(0xff9ebcff),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 32),
            Text(
              verify ? 'Enter your code' : 'Sign in to Loom',
              style: type(36, FontWeight.w500),
            ),
            const SizedBox(height: 8),
            Text(
              verify
                  ? 'Preview code for ${email.text.trim()}'
                  : 'Continue with your Beeper email address.',
              style: type(16, FontWeight.w400, muted(c)),
            ),
            const SizedBox(height: 32),
            Text(
              verify ? 'Six-digit code' : 'Email address',
              style: type(14, FontWeight.w600),
            ),
            const SizedBox(height: 8),
            TextField(
              key: ValueKey(verify),
              controller: verify ? code : email,
              keyboardType: verify
                  ? TextInputType.number
                  : TextInputType.emailAddress,
              autocorrect: false,
              inputFormatters: verify
                  ? [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ]
                  : null,
              onSubmitted: (_) => proceed(),
              decoration: InputDecoration(
                hintText: verify ? '000000' : 'you@example.org',
                errorText: error,
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: busy ? null : proceed,
              style: FilledButton.styleFrom(
                backgroundColor: blue,
                foregroundColor: Colors.white,
                minimumSize: const Size(0, 50),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              child: Text(verify ? 'Open inbox' : 'Continue'),
            ),
            if (verify)
              TextButton(
                onPressed: () => setState(() {
                  request = null;
                  error = null;
                  code.clear();
                }),
                child: const Text('Change email'),
              ),
            const SizedBox(height: 20),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(LucideIcons.flaskConical, size: 16, color: muted(c)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    verify
                        ? 'Use 123456 in this preview.'
                        : 'UI preview. No email will be sent.',
                    style: type(13, FontWeight.w400, muted(c)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
