import "dart:async";

import "package:checks/checks.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/preview.dart";
import "package:material_ui/material_ui.dart";

/// Holds each send open until the test releases it.
class _SlowSend extends MockLoom {
  final pending = <Completer<void>>[];
  final bodies = <String>[];
  @override
  Future<void> sendText({required String roomId, required String body}) {
    bodies.add(body);
    final done = Completer<void>();
    pending.add(done);
    return done.future.then((_) => super.sendText(roomId: roomId, body: body));
  }
}

void main() {
  testWidgets("the attachment tray replaces the outgoing Android keyboard", (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(400, 640);
    addTearDown(t.view.reset);
    await t.runAsync(
      () =>
          (FontLoader("Schibsted Grotesk")..addFont(
                rootBundle.load("assets/SchibstedGrotesk-Regular.ttf"),
              ))
              .load(),
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.fluttercandies/photo_manager"),
      (_) async => 0,
    );
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = MockLoom();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await t.pumpWidget(
      ProviderScope(
        overrides: previewOverrides(session),
        child: MaterialApp(
          theme: ThemeData(fontFamily: "Schibsted Grotesk"),
          home: Conversation(
            session: session,
            person: person,
            initialRoom: person.routes.first.roomId,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final open = find.byTooltip("Attachments");
    final close = find.byTooltip("Keyboard");
    final restingPosition = t.getCenter(open);
    await t.tap(open);
    await t.pump();
    final trayPosition = t.getCenter(close);
    // Android delivers its final IME inset after the focus change. Switch
    // back to attachments before the keyboard has finished hiding.
    for (var i = 0; i < 3; i++) {
      await t.tap(close);
      await t.pump();
      check(t.getCenter(open)).equals(trayPosition);
      t.view.viewInsets = const FakeViewPadding(bottom: 265);
      await t.pump();
      check(t.testTextInput.isVisible).isTrue();
      await t.tapAt(trayPosition);
      await t.pump();
      check(t.getCenter(close)).equals(trayPosition);
      t.view.viewInsets = FakeViewPadding.zero;
      await t.pump();
      check(find.text("Browse").hitTestable()).findsOne();
    }
    // With a hardware keyboard there may never be an inset to take over.
    await t.tap(close);
    await t.pumpAndSettle(const Duration(seconds: 1));
    check(t.getCenter(open)).equals(restingPosition);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  // Android closes the keyboard whenever the field goes read-only (web and
  // macOS keep it), so a send must never make the composer read-only.
  testWidgets("the keyboard stays open through a send on Android", (t) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _SlowSend();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await t.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: person,
            initialRoom: person.routes.first.roomId,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    await t.showKeyboard(field);
    await t.enterText(field, "on my way");
    await t.pump();
    t.testTextInput.log.clear();
    List<String> hides() => [
      for (final call in t.testTextInput.log)
        if (call.method == "TextInput.hide" ||
            call.method == "TextInput.clearClient")
          call.method,
    ];

    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    check(session.pending).length.equals(1);
    check(hides(), because: "closed while the send was pending").isEmpty();

    session.pending.single.complete();
    await t.pumpAndSettle();
    check(hides(), because: "closed after the send").isEmpty();
    check(t.widget<TextField>(field).focusNode!.hasFocus).isTrue();
    check(t.widget<TextField>(field).controller!.text).isEmpty();
  });

  testWidgets("text typed during a send becomes the next message alone", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _SlowSend();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await t.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: person,
            initialRoom: person.routes.first.roomId,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    await t.enterText(field, "on my way");
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    check(t.widget<TextField>(field).controller!.text).isEmpty();
    await t.enterText(field, "ETA 5m");
    await t.pump();
    session.pending.single.complete();
    await t.pumpAndSettle();
    check(t.widget<TextField>(field).controller!.text).equals("ETA 5m");
    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    session.pending.last.complete();
    await t.pumpAndSettle();
    check(session.bodies).deepEquals(["on my way", "ETA 5m"]);
  });

  testWidgets("trackers are stripped as a link is typed, and Undo restores it",
      (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _SlowSend();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await t.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: person,
            initialRoom: person.routes.first.roomId,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final field = find.byType(TextField);
    const tracked = "https://news.example/a?utm_source=x&id=2&fbclid=y";
    await t.enterText(field, "look $tracked");
    await t.pump();
    String text() => t.widget<TextField>(field).controller!.text;
    check(text()).equals("look https://news.example/a?id=2");
    check(find.text("2 trackers removed")).findsOne();

    await t.tap(find.text("Undo"));
    await t.pump();
    check(text()).equals("look $tracked");
    check(find.text("2 trackers removed")).findsNothing();
    // Typing on does not strip the restored link again.
    await t.enterText(field, "look $tracked ok");
    await t.pump();
    check(text()).equals("look $tracked ok");
  });
}
