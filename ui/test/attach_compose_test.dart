import "dart:async";
import "dart:convert";
import "dart:io";

import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:image_picker/image_picker.dart" show XFile;
import "package:loom_ui_shell/attach_panel.dart";
import "package:loom_ui_shell/conversation.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/preview.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

/// Records media sends instead of refusing them like the preview does.
class _Sends extends MockLoom {
  final sent = <(String, String?)>[];

  @override
  Future<void> sendMedia({
    required String roomId,
    required List<int> bytes,
    required String filename,
    required String mimetype,
    String? caption,
    int? width,
    int? height,
    int? durationMs,
  }) async => sent.add((filename, caption));
}

/// A real 1×1 PNG, so thumbnails and the send path can decode it.
final Uint8List _png = base64Decode(
  "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==",
);

void main() {
  testWidgets("three picks stage in the composer; one dropped, two sent", (
    t,
  ) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _Sends();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    final dir = await t.runAsync(() => Directory.systemTemp.createTemp());
    addTearDown(() => dir!.deleteSync(recursive: true));
    final files = [
      for (final name in ["a.png", "b.png", "c.png"])
        XFile(
          (File("${dir!.path}/$name")..writeAsBytesSync(_png)).path,
          name: name,
          mimeType: "image/png",
        ),
    ];
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...previewOverrides(session),
          mergedConversationProvider(
            session,
            person.id,
          ).overrideWithValue(const AsyncData(IListConst([]))),
        ],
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
    await t.pump();
    // The same entry point Browse, the camera, paste and drop use.
    (t.state(find.byType(Conversation)) as dynamic).addPhotos(files);
    await t.pump();
    final staged = find.byType(StagedPicks);
    check(staged).findsOne();
    for (final name in ["a.png", "b.png", "c.png"]) {
      check(find.byTooltip("Remove $name")).findsOne();
    }
    check(find.text("Add a caption")).findsOne();

    await t.tap(find.byTooltip("Remove b.png"));
    await t.pump();
    check(find.byTooltip("Remove b.png")).findsNothing();
    check(find.byTooltip("Remove a.png")).findsOne();
    check(find.byTooltip("Remove c.png")).findsOne();

    await t.enterText(find.byType(TextField), "trip");
    await t.tap(find.byTooltip("Send message"));
    for (var i = 0; i < 20 && session.sent.length < 2; i++) {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await t.pump();
    }
    // The caption rides on the first photo only.
    check(session.sent).deepEquals([("a.png", "trip"), ("c.png", null)]);
    check(staged).findsNothing();
  });

  // #328: a pick that can't be read before its upload said only
  // "Attachment not sent."; the console now says which file and why.
  testWidgets("a pick that can't be read logs its name and error", (t) async {
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel("com.llfbandit.record/messages"),
      (_) async => null,
    );
    final session = _Sends();
    final person = session.book.contacts.firstWhere((p) => p.id == "ines");
    final printed = <String>[];
    await runZoned(
      () async {
        await t.pumpWidget(
          ProviderScope(
            overrides: [
              ...previewOverrides(session),
              mergedConversationProvider(
                session,
                person.id,
              ).overrideWithValue(const AsyncData(IListConst([]))),
            ],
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
        await t.pump();
        final dir = await t.runAsync(() => Directory.systemTemp.createTemp());
        final file = File("${dir!.path}/gone.png")..writeAsBytesSync(_png);
        (t.state(find.byType(Conversation)) as dynamic).addPhotos([
          XFile(file.path, name: "gone.png", mimeType: "image/png"),
        ]);
        await t.pump();
        // Gone between picking and sending.
        dir.deleteSync(recursive: true);
        await t.tap(find.byTooltip("Send message"));
        for (var i = 0; i < 20 && printed.isEmpty; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await t.pump();
        }
      },
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );
    check(session.sent).isEmpty();
    check(find.text("Attachment not sent.")).findsOne();
    check(printed.join("\n"))
      ..contains("Attachment not read: gone.png (image/png)")
      ..contains("PathNotFoundException");
  });
}
