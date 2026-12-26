import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:go_router/go_router.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/app/app.dart" show LoomApp;
import "package:loom_ui_shell/src/app/splash.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/inbox/presentation/inbox_page.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/push/application/web_notifications.dart";
import "package:loom_ui_shell/src/features/session/application/account.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/verification/presentation/onboarding.dart";
import "package:material_ui/material_ui.dart" show BuildContext;

// Opening a room's URL on a cold start (Parker, 12-06): the inbox page sits
// offstage under the room page, where its splash never leaves. Only splashes
// on screen may hold the page's splash, or the web app never shows.
void main() {
  Future<void> open(
    WidgetTester t,
    String path,
    Future<MockLoom?> Function() account,
  ) async {
    t.platformDispatcher.defaultRouteNameTestValue = path;
    addTearDown(t.platformDispatcher.clearDefaultRouteNameTestValue);
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => account())],
        child: const LoomApp(),
      ),
    );
    await t.pump();
    check(Splash.onScreen, because: "starts on the splash").isGreaterThan(0);
    await t.pump(const Duration(milliseconds: 300));
    await t.pumpAndSettle();
  }

  Future<T> later<T>(T value) =>
      Future.delayed(const Duration(milliseconds: 200), () => value);

  testWidgets("a room link signed out ends on sign-in, not the splash", (
    t,
  ) async {
    await open(t, "/room/!x:example.org", () => later(null));
    check(Splash.onScreen).equals(0);
  });

  testWidgets("a room link opens that room once the session is up", (t) async {
    final session = MockLoom();
    final String room = session.book.contacts
        .firstWhere((p) => p.id == "ines")
        .routes
        .first
        .roomId;
    await open(t, "/room/$room", () => later(session));
    check(Splash.onScreen).equals(0);
    check(find.byType(Conversation)).findsOne();
  });

  testWidgets("a link to a room that isn't there falls back to the inbox", (
    t,
  ) async {
    await open(t, "/room/!gone:example.org", () => later(MockLoom()));
    check(Splash.onScreen).equals(0);
    check(find.byType(Inbox)).findsOne();
    check(find.byType(Conversation)).findsNothing();
  });

  testWidgets("an open room listens for notifications once", (t) async {
    // Eli got every notification twice: the room's route stacks a second
    // home page under it, and each listened for messages to notify about.
    final session = _Listeners();
    final String room = session.book.contacts.first.routes.first.roomId;
    t.platformDispatcher.defaultRouteNameTestValue = "/room/$room";
    addTearDown(t.platformDispatcher.clearDefaultRouteNameTestValue);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          accountProvider.overrideWithBuild((_, _) => session),
          webNotificationsProvider.overrideWithBuild((_, _) => true),
        ],
        child: const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
    check(find.byType(Conversation)).findsOne();
    check(session.listeners).equals(1);
  });

  // The room's route has another home page under it, and each looks out for
  // requests to verify. On a cold start the one below waits until it is seen;
  // a link opened later finds it at work.
  for (final cold in [true, false]) {
    group("a request to verify, at a room link "
        "${cold ? "on a cold start" : "opened later"},", () {
      Finder asks() =>
          find.textContaining(RegExp("^Verify .*[?]"), skipOffstage: false);

      /// The room of the first chat, opened for [session] by its link.
      Future<void> link(WidgetTester t, _Asked session) async {
        final String room = session.book.contacts.first.routes.first.roomId;
        await open(t, cold ? "/room/$room" : "/", () => later(session));
        if (cold) return;
        final BuildContext home = t.element(find.byType(VerifyGate));
        GoRouter.of(home).go("/room/$room");
        await t.pumpAndSettle();
      }

      /// Longer than the pause between two looks.
      Future<void> look(WidgetTester t) async {
        await t.pump(const Duration(seconds: 3));
        await t.pumpAndSettle();
      }

      testWidgets("shows once, and so does the next", (t) async {
        final session = _Asked(verified: true);
        await link(t, session);
        check(find.byType(Conversation)).findsOne();
        for (final flow in ["one", "two"]) {
          session.incoming = flow;
          await look(t);
          check(because: flow, asks()).findsOne();
          await look(t);
          check(because: flow, asks()).findsOne();
          await t.tap(find.text("Decline"));
          await look(t);
          check(because: flow, asks()).findsNothing();
        }
        // The page under the room is still there once the room is left.
        GoRouter.of(t.element(find.byType(Conversation))).go("/");
        await t.pumpAndSettle();
        check(find.byType(Conversation)).findsNothing();
        session.incoming = "three";
        await look(t);
        check(asks()).findsOne();
        check(session.declined).deepEquals(["one", "two"]);
      });

      testWidgets("shows once however slowly the answers come", (t) async {
        final session = _Asked(verified: true)
          ..slow = const Duration(milliseconds: 4500);
        await link(t, session);
        session.incoming = "one";
        await t.pump(const Duration(seconds: 12));
        check(asks()).findsOne();
        // The looks that were on their way as it is answered bring nothing up.
        await t.tap(find.text("Decline"));
        await t.pump(const Duration(seconds: 5));
        for (var i = 0; i < 12; i++) {
          await t.pump(const Duration(seconds: 1));
          check(asks()).findsNothing();
        }
      });

      testWidgets("opens the chat once this device is verified", (t) async {
        final session = _Asked(verified: false);
        await link(t, session);
        check(find.text("Unlock your messages")).findsOne();
        session.incoming = "one";
        await look(t);
        check(asks()).findsOne();
        await t.tap(find.text("Accept"));
        await look(t);
        await t.tap(find.text("Done"));
        await look(t);
        check(find.text("Unlock your messages", skipOffstage: false))
            .findsNothing();
        check(find.byType(Conversation)).findsOne();
      });
    });
  }
}

/// The mock, with another of its devices asking to verify this one.
final class _Asked extends MockLoom implements DeviceVerification {
  new({required this.verified});
  final bool verified;

  String? incoming;
  Duration slow = Duration.zero;
  final declined = <String>[];
  bool _done = false;

  @override
  DeviceVerification get verification => this;

  @override
  Future<E2eeStatus> e2EeStatus() async => E2eeStatus(
    deviceId: "MADEUP",
    recovery: "Enabled",
    backup: "Enabled",
    crossSigningComplete: verified,
    deviceVerified: verified,
    hasIdentity: true,
  );

  @override
  Future<String?> incomingVerification() async => incoming;

  @override
  Future<VerificationSnapshot> verificationState({
    required String flowId,
  }) async {
    final state = _done ? "done" : "incoming";
    if (slow > Duration.zero) await Future<void>.delayed(slow);
    return VerificationSnapshot(
      state: state,
      emoji: const [],
      emojiNames: const [],
    );
  }

  @override
  Future<void> verificationAction({
    required String flowId,
    required VerificationAction action,
  }) async {
    incoming = null;
    action == VerificationAction.cancel ? declined.add(flowId) : _done = true;
  }

  @override
  Future<UserTrust> trustOf({required String userId}) async =>
      const UserTrust(verified: false, canVerify: false);
  @override
  Future<String> requestSelfVerification() =>
      throw StateError("not what these tests are about");
  @override
  Future<String> requestUserVerification({required String userId}) =>
      throw StateError("not what these tests are about");
}

/// The mock, counting who listens for notifications.
final class _Listeners extends MockLoom {
  int listeners = 0;

  @override
  Stream<InAppNotice> get notices => Stream.multi((sink) {
    listeners++;
    sink.onCancel = () => listeners--;
  });
}
