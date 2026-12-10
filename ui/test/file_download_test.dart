import "dart:async";
import "dart:io";

import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/preview.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

/// Serves the original bytes for the file and records what was asked for.
class _Files extends MockLoom {
  final asked = <(String, int?, int?)>[];
  @override
  Future<List<int>> mediaBytes({
    required String source,
    int? width,
    int? height,
    Completer<void>? cancellation,
  }) async {
    if (!source.contains("audit")) {
      return await super.mediaBytes(
        source: source,
        width: width,
        height: height,
        cancellation: cancellation,
      );
    }
    asked.add((source, width, height));
    return "# outsider audit\n".codeUnits;
  }
}

void main() {
  testWidgets("tapping a file saves its original bytes under its own name", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final dir = Directory.systemTemp.createTempSync("loom-92");
    addTearDown(() => dir.deleteSync(recursive: true));
    String? suggested;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/file_selector"),
      (call) async {
        if (call.method != "getSavePath") return null;
        suggested = (call.arguments as Map)["suggestedName"] as String?;
        return "${dir.path}/$suggested";
      },
    );
    final session = _Files();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    final room = person.routes.first.roomId;
    const source = '{"url":"mxc://example.test/audit"}';
    final Event file = (
      id: "file",
      roomId: room,
      eventId: "file",
      body: "here is an outsider audit",
      time: DateTime(2026),
      delivery: Delivery.received,
      readAt: null,
      // A bridged name can carry a path; only the last part is used.
      media: const MediaInfo(
        source: source,
        filename: r"../dir\audit.md",
        mimetype: "text/markdown",
      ),
      geo: null,
      html: null,
      reply: null,
      sender: "@sender:example.org",
      senderName: null,
      senderAvatar: null,
      kind: "text",
      edited: false,
      readers: [],
      reactions: {},
      myReactions: {},
      tapbacks: {},
      rejected: null,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...previewOverrides(session),
          mergedConversationProvider(
            session,
            person.id,
          ).overrideWithValue(AsyncData([file].toIList())),
        ],
        child: MaterialApp(
          home: Conversation(
            session: session,
            person: person,
            initialRoom: room,
            tick: () {},
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text(r"../dir\audit.md"));
    await t.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await t.pumpAndSettle();

    // The original, not the thumbnail or a resized copy.
    check(session.asked).deepEquals([(source, null, null)]);
    check(suggested).equals("audit.md");
    check(File("${dir.path}/audit.md").readAsStringSync())
        .equals("# outsider audit\n");
  });
}
