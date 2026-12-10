import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/dto.dart" show InAppNotice;
import "package:loom_ui_shell/inbox.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/splash.dart";
import "package:loom_ui_shell/src/app/app.dart" show LoomApp;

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
    final room = session.book.contacts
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
    final room = session.book.contacts.first.routes.first.roomId;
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
