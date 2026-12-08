import "dart:async";

import "package:checks/checks.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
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
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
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
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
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
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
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
