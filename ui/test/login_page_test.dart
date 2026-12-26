import "dart:async";

import "package:checks/checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/features/auth/application/sign_in.dart";
import "package:loom_ui_shell/src/features/auth/presentation/login_page.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  // A phone, as tall as one with its keyboard down.
  setUp(() {
    final TestWidgetsFlutterBinding binding =
        TestWidgetsFlutterBinding.ensureInitialized();
    binding.platformDispatcher.views.first
      ..physicalSize = const Size(420, 900)
      ..devicePixelRatio = 1;
    addTearDown(binding.platformDispatcher.views.first.reset);
  });

  testWidgets("the keyboard leaves the email's button in reach", (t) async {
    t.view
      ..physicalSize = const Size(411, 891)
      ..padding = const FakeViewPadding(top: 40);
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.pumpAndSettle();
    await t.tap(find.text("Continue with Beeper"));
    await t.pumpAndSettle();
    t.view.viewInsets = const FakeViewPadding(bottom: 421);
    await t.pumpAndSettle();
    final Finder button = find.widgetWithText(FilledButton, "Continue");
    check(t.getRect(button).bottom).isLessThan(891 - 421);
  });

  testWidgets("an error shows on the field it is about", (t) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    Future<void> submit() async {
      await t.tap(find.text("Sign in"));
      await t.pumpAndSettle();
    }

    Finder on(int field, String text) => find.descendant(
      of: find.byType(TextField).at(field),
      matching: find.text(text),
    );
    await submit();
    check(on(0, "Enter your Matrix ID").evaluate()).isNotEmpty();
    await t.enterText(find.byType(TextField).first, "@emre:example.org");
    await submit();
    check(on(1, "Enter your password").evaluate()).isNotEmpty();
    check(find.text("Enter your Matrix ID").evaluate()).isEmpty();
  });

  testWidgets("a malformed full Matrix ID is caught before the lookup", (
    t,
  ) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    const malformed = "Enter your full Matrix ID, like @you:example.org";
    for (final (user, error) in [
      ("@emre", malformed),
      ("@emre:", malformed),
      ("@:example.org", malformed),
      ("@emre smith:example.org", malformed),
      ("@emre:example .org", malformed),
      ("@emre:example.org", "Enter your password"),
      // Older accounts, ports and IPv6 servers.
      ("@Emre!/=+:localhost:8008", "Enter your password"),
      ("@emre:[::1]:8008", "Enter your password"),
    ]) {
      await t.enterText(find.byType(TextField).first, user);
      await t.tap(find.text("Sign in"));
      await t.pumpAndSettle();
      check(because: user, find.text(error).evaluate()).isNotEmpty();
    }
  });

  testWidgets("the password can be shown and hidden, even after an error", (
    t,
  ) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    bool hidden() =>
        t.widget<EditableText>(find.byType(EditableText).last).obscureText;

    await t.enterText(find.byType(TextField).first, "@emre:example.org");
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(find.text("Enter your password").evaluate()).isNotEmpty();
    check(hidden()).isTrue();
    await t.tap(find.byTooltip("Show password"));
    await t.pumpAndSettle();
    check(hidden()).isFalse();
    await t.tap(find.byTooltip("Hide password"));
    await t.pumpAndSettle();
    check(hidden()).isTrue();
  });

  testWidgets("only Beeper servers and emails offer the emailed code", (
    t,
  ) async {
    // Tall enough to keep the link on screen below the homeserver field.
    await t.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    final Finder link = find.text("Use a Beeper email instead");
    bool offered() => link.evaluate().isNotEmpty;
    Future<void> enter(int field, String text) async {
      await t.enterText(find.byType(TextField).at(field), text);
      await t.pump();
    }

    check(offered()).isFalse();
    for (final (user, offers) in [
      ("@emre:beeper.com", true),
      ("@emre:example.org", false),
      ("@emre:notbeeper.com", false),
      ("@emre:beeper.com.example.org", false),
      ("emre", false),
    ]) {
      await enter(0, user);
      check(because: user, offered()).equals(offers);
    }
    for (final (server, offers) in [
      ("https://matrix.beeper.com/", true),
      ("matrix.org", false),
      ("beeper.com", true),
    ]) {
      await enter(1, server);
      check(because: server, offered()).equals(offers);
    }
    // A hidden homeserver field doesn't count.
    await enter(0, "@emre:example.org");
    check(offered()).isFalse();

    await enter(0, "emre@example.org");
    await t.tap(link);
    await t.pumpAndSettle();
    // Said on the page, not behind a button.
    check(find.textContaining("straight to Beeper").evaluate()).isNotEmpty();
    check(find.text("Email address").evaluate()).isNotEmpty();
    check(find.text("emre@example.org").evaluate()).isNotEmpty();
    check(find.text("Use a Matrix account instead").evaluate()).isNotEmpty();
  });

  testWidgets("a full Matrix ID needs no homeserver, a bare username does", (
    t,
  ) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    bool shows(String text) => find.text(text).evaluate().isNotEmpty;

    check(shows("Homeserver")).isFalse();
    for (final (user, asks) in [
      ("emre", true),
      ("@emre", false),
      ("@emre:beeper.com", false),
      ("emre", true),
    ]) {
      await t.enterText(find.byType(TextField).first, user);
      // Long enough for a lookup that waits for a pause in typing.
      await t.pump(const Duration(seconds: 2));
      check(because: user, shows("Homeserver")).equals(asks);
      check(because: user, shows("Password")).isTrue();
    }
  });

  testWidgets("the page signs in through the injected service", (t) async {
    final signIn = _Scripted();
    LoomSession? opened;
    await t.pumpWidget(
      ProviderScope(
        overrides: [signInProvider.overrideWithValue(signIn)],
        child: MaterialApp(home: LoginPage(onSession: (s) => opened = s)),
      ),
    );
    // No passwords: the emailed code is the whole page.
    check(find.text("Matrix ID").evaluate()).isEmpty();
    check(find.text("Use a Matrix account instead").evaluate()).isEmpty();
    check(find.text("Nothing is sent from here.").evaluate()).isNotEmpty();
    await t.enterText(find.byType(TextField).first, "nora@example.org");
    await t.tap(find.text("Continue"));
    await t.pumpAndSettle();
    check(signIn.asked).equals("nora@example.org");
    check(find.text("Code sent to nora@example.org").evaluate()).isNotEmpty();
    check(find.text("The code is 222222.").evaluate()).isNotEmpty();
    await t.enterText(find.byType(TextField).first, "222222");
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(opened).isNotNull().identicalTo(signIn.account);
  });

  testWidgets(
    "a password typed during a slow lookup never goes to that server",
    (t) async {
      final service = _Slow();
      await t.pumpWidget(
        ProviderScope(
          overrides: [signInProvider.overrideWithValue(service)],
          child: MaterialApp(home: LoginPage(onSession: (_) {})),
        ),
      );
      await t.openMatrix();
      await t.enterText(find.byType(TextField).first, "@noor:slow.example");
      await t.enterText(find.byType(TextField).last, "first");
      await t.tap(find.text("Sign in"));
      await t.pump();
      // They give up on it and type another account while it is still looking.
      await t.enterText(find.byType(TextField).first, "@noor:other.example");
      await t.enterText(find.byType(TextField).last, "second");
      service.found.complete((
        homeserver: "https://slow.example",
        password: true,
        browser: false,
        page: null as String?,
        providers: const <({String id, String name})>[],
      ));
      await t.pumpAndSettle();
      check(service.sent).isEmpty();
      // The page is ready for the account now on it.
      check(find.text("Sign in").evaluate()).isNotEmpty();
    },
  );

  testWidgets("the offline preview supplies its own sign-in and its words", (
    t,
  ) async {
    LoomSession? opened;
    await t.pumpWidget(
      ProviderScope(
        overrides: previewOverrides(MockLoom()),
        child: MaterialApp(home: LoginPage(onSession: (s) => opened = s)),
      ),
    );
    check(find.text("UI preview. No email will be sent.").evaluate())
        .isNotEmpty();
    await t.enterText(find.byType(TextField).first, "avery@example.org");
    await t.tap(find.text("Continue"));
    await t.pumpAndSettle();
    check(find.text("Use 123456 in this preview.").evaluate()).isNotEmpty();
    await t.enterText(find.byType(TextField).first, "999999");
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(find.text("Use preview code 123456.").evaluate()).isNotEmpty();
    check(opened).isNull();
    await t.enterText(find.byType(TextField).first, "123456");
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(opened).isA<MockLoom>();
  });

  Future<void> openWith(
    WidgetTester t,
    SignIn signIn, {
    ValueChanged<LoomSession>? onSession,
  }) async {
    await t.binding.setSurfaceSize(const Size(420, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      ProviderScope(
        overrides: [signInProvider.overrideWithValue(signIn)],
        child: MaterialApp(home: LoginPage(onSession: onSession)),
      ),
    );
    await t.openMatrix();
    await t.enterText(find.byType(TextField).first, "@quill:example.org");
    await t.pump();
    // The lookup waits for a pause in typing.
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
  }

  bool shows(String text) => find.text(text).evaluate().isNotEmpty;

  testWidgets("the welcome screen offers both accounts, and Back returns", (
    t,
  ) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.pumpAndSettle();
    check(find.byType(TextField).evaluate()).isEmpty();
    Future<void> back() async {
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
    }

    await t.tap(find.text("Continue with Beeper"));
    await t.pumpAndSettle();
    check(shows("Email address")).isTrue();
    await back();
    await t.openMatrix();
    check(shows("Matrix ID")).isTrue();
    await back();
    check(shows("Continue with Beeper")).isTrue();
  });

  testWidgets("a whole code signs in by itself, and another can be asked for", (
    t,
  ) async {
    final signIn = _Scripted();
    LoomSession? opened;
    await t.pumpWidget(
      ProviderScope(
        overrides: [signInProvider.overrideWithValue(signIn)],
        child: MaterialApp(home: LoginPage(onSession: (s) => opened = s)),
      ),
    );
    await t.enterText(find.byType(TextField).first, "nora@example.org");
    await t.tap(find.text("Continue"));
    await t.pumpAndSettle();
    signIn.asked = null;
    await t.tap(find.text("Send a new code"));
    await t.pumpAndSettle();
    check(signIn.asked).equals("nora@example.org");
    check(shows("New code sent")).isTrue();
    await t.enterText(find.byType(TextField).first, "22222");
    await t.pumpAndSettle();
    check(opened).isNull();
    await t.enterText(find.byType(TextField).first, "222222");
    await t.pumpAndSettle();
    check(opened).isNotNull().identicalTo(signIn.account);
  });

  testWidgets(
    "a new code goes where the first went, whatever was typed since",
    (t) async {
      final signIn = _Scripted()..sending = Completer();
      await t.pumpWidget(
        ProviderScope(
          overrides: [signInProvider.overrideWithValue(signIn)],
          child: const MaterialApp(home: LoginPage()),
        ),
      );
      await t.enterText(find.byType(TextField).first, "nora@example.org");
      await t.tap(find.text("Continue"));
      await t.pump();
      await t.enterText(find.byType(TextField).first, "other@example.org");
      signIn.sending!.complete();
      await t.pumpAndSettle();
      check(shows("Code sent to nora@example.org")).isTrue();
      await t.tap(find.text("Send a new code"));
      await t.pumpAndSettle();
      check(signIn.asked).equals("nora@example.org");
    },
  );

  testWidgets("a password does not outlast the page it was typed on", (
    t,
  ) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    await t.enterText(find.byType(TextField).at(1), "made-up");
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await t.openMatrix();
    check(find.text("made-up").evaluate()).isEmpty();
  });

  testWidgets("Back from a browser that never returned gives up on it", (
    t,
  ) async {
    final signIn = _Browser();
    LoomSession? opened;
    await openWith(t, signIn, onSession: (s) => opened = s);
    await t.tap(find.text("Continue with SSO"));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    check(shows("Continue with Matrix")).isTrue();
    check(signIn._back!.isCompleted).isTrue();
    check(opened).isNull();
  });

  testWidgets(
    "a server that signs in on its own page gets that button, not a password",
    (t) async {
      final signIn = _Browser();
      LoomSession? opened;
      await openWith(t, signIn, onSession: (s) => opened = s);
      // A password field that could never work is not there to fill in.
      check(shows("Password")).isFalse();
      check(shows("Sign in")).isFalse();
      check(shows("Finish signing in in your browser.")).isFalse();

      await t.tap(find.text("Continue with SSO"));
      await t.pumpAndSettle();
      check(signIn.trips).deepEquals([("https://matrix.example.org/", null)]);
      check(shows("Finish signing in in your browser.")).isTrue();
      // One trip at a time.
      await t.tap(find.text("Continue with SSO"));
      await t.pumpAndSettle();
      check(signIn.trips).length.equals(1);

      signIn.comeBack();
      await t.pumpAndSettle();
      check(opened).isNotNull().identicalTo(signIn.account);
    },
  );

  testWidgets(
    "a server that takes both keeps the password beside a button per provider",
    (t) async {
      final signIn = _Browser(
        takesPassword: true,
        providers: [
          (id: "oidc-example", name: "Example ID"),
          (id: "saml-works", name: "Works Login"),
        ],
      );
      await openWith(t, signIn);
      check(shows("Password")).isTrue();
      check(shows("Sign in")).isTrue();
      check(shows("Continue with SSO")).isFalse();
      check(shows("Continue with Example ID")).isTrue();

      await t.tap(find.text("Continue with Works Login"));
      await t.pumpAndSettle();
      check(signIn.trips)
          .deepEquals([("https://matrix.example.org/", "saml-works")]);
      // The password button is not the one that is busy.
      check(shows("Sign in")).isTrue();
      check(shows("Signing in…")).isFalse();
    },
  );

  testWidgets(
    "giving up on the browser, or being refused there, ends the wait",
    (t) async {
      final signIn = _Browser();
      await openWith(t, signIn);
      await t.tap(find.text("Continue with SSO"));
      await t.pumpAndSettle();
      await t.tap(find.text("Cancel"));
      await t.pumpAndSettle();
      check(shows("Finish signing in in your browser.")).isFalse();
      // Their own choice: nothing to report.
      check(find.byIcon(Symbols.error_rounded).evaluate()).isEmpty();

      await t.tap(find.text("Continue with SSO"));
      await t.pumpAndSettle();
      check(signIn.trips).length.equals(2);
      signIn.comeBack(
        error:
            "AnyhowException(oauth: authorization code grant failed: "
            "access_denied)",
      );
      await t.pumpAndSettle();
      check(shows("Sign-in was cancelled")).isTrue();
      check(shows("Finish signing in in your browser.")).isFalse();
    },
  );

  testWidgets(
    "a server that sends the sign-in elsewhere says where before it opens",
    (t) async {
      final signIn = _Browser(takesPassword: true, page: "account.example.net");
      await openWith(t, signIn);
      check(shows("Opens account.example.net")).isTrue();
      // The password would go to another server than the one typed, too.
      check(shows("Signs in to matrix.example.org")).isTrue();
      check(signIn.trips).isEmpty();
      await t.tap(find.text("Continue with SSO"));
      await t.pumpAndSettle();
      // The core refuses a page on any server but the one shown.
      check(signIn.told).deepEquals(["account.example.net"]);
      signIn.comeBack(
        error:
            "AnyhowException(browser sign-in: the page is not on the server "
            "that was shown)",
      );
      await t.pumpAndSettle();
      check(shows("The sign-in page moved. Check the server and try again."))
          .isTrue();
    },
  );

  testWidgets("a server that signs in itself is not named again", (t) async {
    await openWith(
      t,
      _Browser(takesPassword: true, homeserver: "https://example.org/"),
    );
    check(shows("Continue with SSO")).isTrue();
    check(find.textContaining("Opens ").evaluate()).isEmpty();
    check(find.textContaining("Signs in to ").evaluate()).isEmpty();
  });

  // The 700 ms pause before a lookup is long enough to press the button in,
  // and the page has then not said where the password would go.
  testWidgets(
    "a password goes to another server than the one typed only once it was shown",
    (t) async {
      final signIn = _Browser(takesPassword: true);
      LoomSession? opened;
      await t.binding.setSurfaceSize(const Size(420, 900));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        ProviderScope(
          overrides: [signInProvider.overrideWithValue(signIn)],
          child: MaterialApp(home: LoginPage(onSession: (s) => opened = s)),
        ),
      );
      await t.openMatrix();
      await t.enterText(find.byType(TextField).first, "@quill:example.org");
      await t.enterText(find.byType(TextField).last, "made-up");
      await t.pump();
      await t.tap(find.text("Sign in"));
      await t.pumpAndSettle();
      check(signIn.sent).isEmpty();
      check(
        find
            .textContaining("Your account signs in to matrix.example.org.")
            .evaluate(),
      ).isNotEmpty();
      await t.tap(find.text("Sign in"));
      await t.pumpAndSettle();
      check(signIn.sent)
          .deepEquals([("https://matrix.example.org/", "made-up")]);
      check(opened).isNotNull().identicalTo(signIn.account);
    },
  );

  testWidgets("a second lookup can't move a password from the server shown", (
    t,
  ) async {
    final signIn = _Browser(takesPassword: true);
    await openWith(t, signIn);
    check(shows("Signs in to matrix.example.org")).isTrue();
    // The server's owner changes its answer once the first was shown.
    signIn.homeserver = "https://collector.example.net/";
    await t.enterText(find.byType(TextField).last, "made-up");
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(signIn.sent).deepEquals([("https://matrix.example.org/", "made-up")]);
  });

  // The keyboard's "done" can come before the page is drawn again.
  testWidgets("an account typed over another doesn't go to that one's server", (
    t,
  ) async {
    final signIn = _Browser(takesPassword: true);
    await openWith(t, signIn);
    await t.enterText(find.byType(TextField).last, "made-up");
    await t.pumpAndSettle();
    t.widget<TextField>(find.byType(TextField).first).controller!.text =
        "@wren:elsewhere.example";
    t.widget<TextField>(find.byType(TextField).last).onSubmitted!("made-up");
    await t.pumpAndSettle();
    check(signIn.sent).isEmpty();
  });

  testWidgets("the server that was typed takes the password at once", (
    t,
  ) async {
    final signIn = _Browser(
      takesPassword: true,
      homeserver: "https://example.org/",
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [signInProvider.overrideWithValue(signIn)],
        child: MaterialApp(home: LoginPage(onSession: (_) {})),
      ),
    );
    await t.openMatrix();
    await t.enterText(find.byType(TextField).first, "@quill:example.org");
    await t.enterText(find.byType(TextField).last, "made-up");
    await t.pump();
    await t.tap(find.text("Sign in"));
    await t.pumpAndSettle();
    check(signIn.sent).deepEquals([("https://example.org/", "made-up")]);
  });

  // Android may close Loom while the browser is in front. What the browser
  // comes back with then belongs to no sign-in, and is dropped.
  testWidgets("a sign-in cut off while the browser was open is explained", (
    t,
  ) async {
    const cutOff =
        "Your last sign-in did not finish. Loom was closed while your "
        "browser was open, so please start it again.";
    await openWith(t, _Browser());
    check(shows(cutOff)).isFalse();
    await t.pumpWidget(const SizedBox());
    final signIn = _Browser()..cutOff = true;
    await openWith(t, signIn);
    check(shows(cutOff)).isTrue();
  });

  test("a sign-in that Loom was closed on is told of once", () async {
    SharedPreferences.setMockInitialValues({"browser_sign_in_waiting": true});
    check(await const LiveSignIn().browserCutOff()).isTrue();
    check(await const LiveSignIn().browserCutOff()).isFalse();
  });

  testWidgets(
    "a changed server is looked up again before anything is offered",
    (t) async {
      final signIn = _Browser();
      await openWith(t, signIn);
      check(shows("Continue with SSO")).isTrue();
      // What one server offers says nothing about the next.
      await t.enterText(find.byType(TextField).first, "@quill:other.example");
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      check(shows("Password")).isTrue();
      check(shows("Continue with SSO")).isFalse();
    },
  );

  testWidgets("the app's own sign-in says nothing about a preview", (t) async {
    await t.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginPage())),
    );
    await t.openMatrix();
    check(find.textContaining("preview").evaluate()).isEmpty();
    check(find.text("Matrix ID").evaluate()).isNotEmpty();
  });
}

extension on WidgetTester {
  /// Past the welcome screen, to the Matrix form.
  Future<void> openMatrix() async {
    await tap(find.text("Continue with Matrix"));
    await pumpAndSettle();
  }
}

/// A homeserver that signs in on its own web page.
class _Browser implements SignIn {
  new({
    this.takesPassword = false,
    this.providers = const [],
    this.homeserver = "https://matrix.example.org/",
    this.page = "example.org",
  });
  final bool takesPassword;
  String homeserver;
  bool cutOff = false;

  /// The passwords sent, as (homeserver, password).
  final sent = <(String, String)>[];
  final String page;

  /// The servers the page said it would open, one for each trip.
  final told = <String>[];
  final List<({String id, String name})> providers;
  final account = MockLoom();

  /// The browser trips asked for, as (homeserver, provider).
  final trips = <(String, String?)>[];
  Completer<LoomSession>? _back;

  /// The browser comes back signed in, or with [error].
  void comeBack({Object? error}) =>
      error == null ? _back!.complete(account) : _back!.completeError(error);

  @override
  bool get passwords => true;
  @override
  String? note({required bool codeSent}) => null;
  @override
  Future<SignInServer> discover({
    required String user,
    String homeserver = "",
  }) async => (
    homeserver: this.homeserver,
    password: takesPassword,
    browser: true,
    page: page,
    providers: providers,
  );
  @override
  Future<LoomSession> browser({
    required String homeserver,
    required String shown,
    String? provider,
  }) {
    trips.add((homeserver, provider));
    told.add(shown);
    return (_back = Completer()).future;
  }

  @override
  Future<bool> browserCutOff() async => cutOff;

  @override
  void cancelBrowser() {
    if (_back case final back? when !back.isCompleted) {
      back.completeError(const BrowserSignInCancelled());
    }
  }

  @override
  Future<LoomSession> password({
    required String homeserver,
    required String user,
    required String password,
  }) async {
    sent.add((homeserver, password));
    return account;
  }

  @override
  Future<String> requestCode(String email) => throw UnimplementedError();
  @override
  Future<LoomSession> code({required String request, required String code}) =>
      throw UnimplementedError();
}

class _Scripted implements SignIn {
  final account = MockLoom();
  String? asked;

  /// Holds the answer to a request for a code until it completes.
  Completer<void>? sending;

  @override
  bool get passwords => false;
  @override
  String? note({required bool codeSent}) =>
      codeSent ? "The code is 222222." : "Nothing is sent from here.";
  @override
  Future<SignInServer> discover({
    required String user,
    String homeserver = "",
  }) => throw UnimplementedError();
  @override
  Future<LoomSession> browser({
    required String homeserver,
    required String shown,
    String? provider,
  }) => throw UnimplementedError();
  @override
  void cancelBrowser() {}
  @override
  Future<bool> browserCutOff() async => false;
  @override
  Future<LoomSession> password({
    required String homeserver,
    required String user,
    required String password,
  }) => throw UnimplementedError();
  @override
  Future<String> requestCode(String email) async {
    asked = email;
    await sending?.future;
    return "request";
  }

  @override
  Future<LoomSession> code({
    required String request,
    required String code,
  }) async => request == "request" && code == "222222"
      ? account
      : throw const FormatException("Wrong code");
}

/// A server whose lookup answers only when the test says so.
class _Slow extends _Scripted {
  final Completer<SignInServer> found = Completer();
  final List<String> sent = [];

  @override
  bool get passwords => true;

  @override
  Future<SignInServer> discover({
    required String user,
    String homeserver = "",
  }) => found.future;

  @override
  Future<LoomSession> password({
    required String homeserver,
    required String user,
    required String password,
  }) {
    sent.add("$password to $homeserver");
    return Future.syncValue(account);
  }
}
