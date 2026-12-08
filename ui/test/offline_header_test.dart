import "dart:async";

import "package:checks/checks.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:material_ui/material_ui.dart";

/// Sync statuses come from the test, as the core reports each sync request.
class _Flaky extends MockLoom {
  final status = StreamController<String>();
  @override
  Stream<String> startSync() => status.stream;
}

void main() {
  testWidgets("the header says offline only once sync keeps failing", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _Flaky();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    await t.pumpWidget(
      ProviderScope(
        overrides: [accountProvider.overrideWithBuild((_, _) => session)],
        child: MaterialApp(
          home: Conversation(session: session, person: person, tick: () {}),
        ),
      ),
    );
    Future<bool> after(
      Duration wait, [
      List<String> statuses = const [],
    ]) async {
      statuses.forEach(session.status.add);
      await t.pump();
      await t.pump(wait);
      return find.text("Offline · reconnecting").evaluate().isNotEmpty;
    }

    check(await after(Duration.zero, ["running"])).isFalse();
    // One failed request that the next one recovers from: no flash, and
    // the pending 10 s check is dropped with the success.
    check(await after(const Duration(seconds: 1), ["error: paused"])).isFalse();
    check(await after(const Duration(seconds: 15), ["running"])).isFalse();
    // Failing for 10 s straight shows it; the first success clears it.
    check(await after(const Duration(seconds: 9), ["error: gone"])).isFalse();
    check(await after(const Duration(seconds: 2))).isTrue();
    check(await after(Duration.zero, ["running"])).isFalse();
    // Two failures in a row show it at once.
    check(await after(Duration.zero, ["error: a", "error: b"])).isTrue();
    await session.status.close();
  });
}
