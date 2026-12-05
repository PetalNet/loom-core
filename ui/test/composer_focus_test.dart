import "dart:async";

import "package:flutter/foundation.dart";
import "package:flutter/services.dart";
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
    expect(session.pending, hasLength(1));
    expect(hides(), isEmpty, reason: "closed while the send was pending");

    session.pending.single.complete();
    await t.pumpAndSettle();
    expect(hides(), isEmpty, reason: "closed after the send");
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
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
    expect(t.widget<TextField>(field).controller!.text, isEmpty);
    await t.enterText(field, "ETA 5m");
    await t.pump();
    session.pending.single.complete();
    await t.pumpAndSettle();
    expect(t.widget<TextField>(field).controller!.text, "ETA 5m");
    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    session.pending.last.complete();
    await t.pumpAndSettle();
    expect(session.bodies, ["on my way", "ETA 5m"]);
  });
}
