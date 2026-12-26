import "dart:async";
import "dart:convert";

import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:image_picker/image_picker.dart" show XFile;
import "package:loom_ui_shell/src/features/composer/presentation/attach_panel.dart";
import "package:loom_ui_shell/src/features/conversation/application/composer.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/message_parts.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/timeline_divider.dart";
import "package:loom_ui_shell/src/features/media/data/media_drafts.dart";
import "package:loom_ui_shell/src/features/media/data/staged_drafts.dart";
import "package:loom_ui_shell/src/features/media/data/voice_recorder.dart";
import "package:loom_ui_shell/src/features/networks/registry.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/contacts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/drafts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/network.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/unified_rooms.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/unsent.dart";
import "package:loom_ui_shell/src/features/openbubbles/data/backup.dart";
import "package:loom_ui_shell/src/features/openbubbles/presentation/local_page.dart";
import "package:loom_ui_shell/src/features/people/application/people.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/application/account.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/settings/application/control.dart";
import "package:loom_ui_shell/src/shared/storage.dart";
import "package:material_ui/material_ui.dart";
import "package:riverpod_annotation/experimental/scope.dart";

import "chat_scope.dart";

const Direct route = (
  sender: "mailto:me@example.org",
  peer: "tel:+14155550123",
);
const channel = MethodChannel("dev.petalnet.loom/local_imessage");

/// A session that keeps staged files on the device, as a signed-in one does.
class _Stores extends MockLoom {
  new() : super(now: DateTime.now().subtract(const Duration(days: 1)));

  @override
  bool get storesOnDevice => true;
}

/// A file that is saved at once, but takes until [ready] to read for sending.
class _SlowFile extends XFile {
  new(this.ready, String name)
    : super.fromData(
        Uint8List(8),
        path: name,
        name: name,
        mimeType: "application/pdf",
      );

  final Future<void> ready;
  bool _saving = false;

  // Only a draft looks at the length first.
  @override
  Future<int> length() {
    _saving = true;
    return super.length();
  }

  @override
  Future<Uint8List> readAsBytes() async {
    if (!_saving) await ready;
    _saving = false;
    return await super.readAsBytes();
  }
}

class _Chat {
  new({UnsentItems? unsent}) : network = OpenBubblesNetwork(unsent: unsent);
  final OpenBubblesNetwork network;
  final calls = <Wire>[];
  String scope = "account-a";
  String? code;
  bool unavailable = false;

  /// While set, the worker's answer to a send or change waits for it.
  Future<void>? hold;
  final rows = <Wire>[
    for (final mine in [true, false])
      {
        "id": mine ? "one" : "two",
        "sender": mine ? route.sender : route.peer,
        "recipient": mine ? route.peer : route.sender,
        "mine": mine,
        "text": mine ? "Mine" : "Theirs",
        "status": mine ? "submitted" : "received",
        "actionable": true,
        "time": DateTime.now().millisecondsSinceEpoch,
      },
  ];

  Future<void> open(
    WidgetTester t, {
    bool unified = false,
    bool archive = false,
    MockLoom? stores,
  }) async {
    const alerts = MethodChannel("dev.petalnet.loom/imessage_alerts");
    final TestDefaultBinaryMessenger messenger =
        t.binding.defaultBinaryMessenger..setMockMethodCallHandler(
          alerts,
          (_) async => {
            "background": false,
            "enabled": true,
            "permission": false,
            "preview": "private",
          },
        );
    addTearDown(() => messenger.setMockMethodCallHandler(alerts, null));
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      network.dispose();
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      final request = jsonDecode(call.arguments! as String) as Wire;
      if (!const {
        "poll",
        "restore",
        "typing",
        "read",
      }.contains(request["type"])) {
        calls.add(request);
      }
      if (request["op"] == "stage") {
        final int length = base64Decode(request["data"]! as String).length;
        return jsonEncode({"offset": (request["offset"]! as int) + length});
      }
      if (const {
        "send",
        "sendMedia",
        "reaction",
        "edit",
        "unsend",
      }.contains(request["type"])) {
        await hold;
      }
      if (request["type"] == "clearHistory" && code == null) rows.clear();
      return jsonEncode({
        "stage": "registered",
        "connected": true,
        "handles": [route.sender],
        "messages": rows,
        "historyScope": scope,
        "errorCode": code,
        "historyUnavailable": unavailable,
      });
    });
    await network.request("restore");
    // The first message to someone new: the worker has none of the chat.
    if (rows.isEmpty) network.beginDirect(route);
    {
      const record = MethodChannel("com.llfbandit.record/messages");
      messenger.setMockMethodCallHandler(record, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(record, null));
      // Preview chats sit at fixed times of today; yesterday keeps them older
      // than this test's messages whatever hour or time zone it runs in.
      final MockLoom session =
          stores ??
          MockLoom(now: DateTime.now().subtract(const Duration(days: 1)));
      String room = localRoomId(route, scope);
      if (archive) {
        network.backup = Backup(
          skipped: 0,
          chats: [
            BackupChat(
              id: "archive-1",
              title: "History",
              messages: [
                BackupMessage(
                  id: "a1",
                  sender: route.peer,
                  text: "Archived message",
                  mine: false,
                  time: DateTime.now(),
                  hasAttachments: false,
                ),
              ],
            ),
          ],
        );
        final container = ProviderContainer.test(
          overrides: previewOverrides(session),
        );
        room = archiveSummaries(
          network,
          session.userId(),
          container.read(controlProvider(session)),
        ).single.id;
      }
      final Contact original = session.book.contacts.firstWhere(
        (p) => p.id == "ines",
      );
      final person = Contact(
        id: original.id,
        name: original.name,
        kind: original.kind,
        routes: [
          if (unified) ...original.routes,
          Endpoint(roomId: room, network: Network.imessage, handle: route.peer),
        ],
      );
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            ...previewOverrides(session),
            networkRegistryProvider(session).overrideWith((ref) {
              final Control prefs = ref.read(controlProvider(session));
              return NetworkRegistry([
                MatrixAdapter(session, prefs),
                OpenBubblesAdapter(session, prefs, network, readOnly: archive),
              ]);
            }),
            openBubblesProvider.overrideWithValue(network),
            contactsProvider(session)
                .overrideWithValue(AsyncData([person].lock)),
          ],
          child: MaterialApp(
            home: Conversation(person: person, initialRoom: room),
          ),
        ),
      );
      await t.pumpAndSettle();
    }
  }
}

@Dependencies([Composer])
void main() {
  testWidgets(
    "choosing a new recipient opens Loom before any message is sent",
    (t) async {
      // Preview chats sit at fixed times of today; yesterday keeps them older
      // than this test's messages whatever hour or time zone it runs in.
      final session = MockLoom(
        now: DateTime.now().subtract(const Duration(days: 1)),
      );
      final network = OpenBubblesNetwork()
        ..state = {
          "connected": true,
          "handles": [route.sender],
        };
      addTearDown(network.dispose);
      const record = MethodChannel("com.llfbandit.record/messages");
      final TestDefaultBinaryMessenger messenger =
          t.binding.defaultBinaryMessenger
            ..setMockMethodCallHandler(record, (_) async => null);
      addTearDown(() => messenger.setMockMethodCallHandler(record, null));
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            accountProvider.overrideWithBuild((_, _) => session),
            cacheStorageProvider.overrideWithValue(null),
            openBubblesProvider.overrideWithValue(network),
          ],
          child: Consumer(
            builder: (context, ref, child) {
              ref.watch(accountProvider);
              return MaterialApp(home: DirectPage(sender: route.sender));
            },
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), route.peer);
      await t.tap(find.text("Continue"));
      await t.pumpAndSettle();
      check(find.byType(Conversation)).findsOne();
      check(network.chats[route]!).isEmpty();
      await t.pumpWidget(const SizedBox.shrink());
      await t.pump();
      check(network.chats).isEmpty();
    },
  );

  Future<void> menu(WidgetTester t, String text) async {
    await t.longPress(find.text(text));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, String text) async {
    await t.tap(find.text(text));
    await t.pumpAndSettle();
  }

  testWidgets(
    "A backup uses the shared history without exposing a composer or live actions",
    (t) async {
      final chat = _Chat();
      await chat.open(t, archive: true);
      check(find.text("Read-only history")).findsOne();
      check(find.byType(EditableText)).findsNothing();
      await menu(t, "Archived message");
      check(find.text("Copy")).findsOne();
      check(find.text("Reply")).findsNothing();
      check(find.text("Delete for me")).findsNothing();
      check(chat.calls).isEmpty();
    },
  );

  testWidgets(
    "Combined chat sends, replies and reacts through the local bridge",
    (t) async {
      final chat = _Chat();
      await chat.open(t, unified: true);
      check(find.text("Theirs")).findsOne();
      await menu(t, "Theirs");
      check(find.text("More reactions")).findsNothing();
      await tap(t, "👍");
      check(chat.calls.last["type"]).equals("reaction");
      check(chat.calls.last["reaction"]).equals("like");
      check(chat.calls.last["targetId"]).equals("two");
      await menu(t, "Theirs");
      await tap(t, "Reply");
      await t.enterText(find.byType(EditableText), "Reply here");
      await t.pumpAndSettle();
      await t.tap(find.byTooltip("Send message"));
      await t.pumpAndSettle();
      check(chat.calls.last["type"]).equals("send");
      check(chat.calls.last["recipient"]).equals(route.peer);
      check(chat.calls.last["replyTo"]).equals("two");
      check(chat.calls.last["text"]).equals("Reply here");
      await menu(t, "Mine");
      await tap(t, "Edit");
      await t.enterText(find.byType(EditableText), "Edited here");
      await t.pumpAndSettle();
      await t.tap(find.byTooltip("Send message"));
      await t.pumpAndSettle();
      check(chat.calls.last["type"]).equals("edit");
      check(chat.calls.last["targetId"]).equals("one");
      check(chat.calls.last["text"]).equals("Edited here");
    },
  );

  Future<void> write(WidgetTester t, String text) async {
    await t.enterText(find.byType(EditableText), text);
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
  }

  String bar(WidgetTester t) =>
      t.widget<EditableText>(find.byType(EditableText)).controller.text;

  testWidgets("an iMessage chat offers no thread", (t) async {
    final chat = _Chat();
    await chat.open(t);
    await menu(t, "Theirs");
    check(find.text("Reply")).findsOne();
    check(find.text("Reply in thread")).findsNothing();
  });

  testWidgets("sends that fail one after another all return to the bar", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "First thought");
    await write(t, "Second thought");
    // Both show in the chat while they wait, and the bar is free.
    check(find.text("First thought")).findsOne();
    check(find.text("Second thought")).findsOne();
    check(bar(t)).equals("");
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(chat.calls.where((c) => c["type"] == "send").map((c) => c["text"]))
        .deepEquals(["First thought", "Second thought"]);
    // Neither stays in the chat, and neither is lost.
    check(chat.network.chats[route]!.keys).deepEquals(["one", "two"]);
    check(bar(t)).equals("First thought\nSecond thought");
  });

  testWidgets("a send that fails under a message being typed keeps both", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "First thought");
    await write(t, "Second thought");
    await t.enterText(find.byType(EditableText), "Still typing");
    await t.pump();
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(bar(t)).equals("First thought\nSecond thought\nStill typing");
    // The caret is still at the end of what was being typed.
    check(
      t
          .widget<EditableText>(find.byType(EditableText))
          .controller
          .selection
          .extentOffset,
    ).equals(bar(t).length);
  });

  testWidgets("a send that fails during an edit returns after the edit", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "First thought");
    await t.enterText(find.byType(EditableText), "Still typing");
    await menu(t, "Mine");
    await tap(t, "Edit");
    await t.enterText(find.byType(EditableText), "Revised");
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(bar(t)).equals("Revised");
    chat.code = null;
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    check(chat.calls.last["type"]).equals("edit");
    check(chat.calls.last["text"]).equals("Revised");
    check(bar(t)).equals("First thought\nStill typing");
  });

  XFile pdf(String name) => XFile.fromData(
    Uint8List(8),
    path: name,
    name: name,
    mimeType: "application/pdf",
  );

  @Dependencies([Composer])
  Composer composer(WidgetTester t) =>
      chatContainer(t).read(composerProvider.notifier);

  @Dependencies([Composer])
  Future<void> attach(
    WidgetTester t,
    List<String> names,
    String caption,
  ) async {
    composer(t).addPhotos(names.map(pdf).toList());
    await t.pump();
    await t.enterText(find.byType(EditableText), caption);
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
  }

  List<Object?> sent(_Chat chat) => [
    for (final c in chat.calls)
      if (c["type"] == "send")
        c["text"]
      else if (c["type"] == "sendMedia")
        c["name"],
  ];

  testWidgets("messages can follow a file that is still uploading", (t) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await attach(t, ["a.pdf"], "The lease");
    // It is in the chat, and the bar is free.
    check(find.text("The lease")).findsOne();
    check(find.byType(StagedPicks)).findsNothing();
    check(find.byTooltip("Record voice").hitTestable()).findsOne();
    await write(t, "Have a look");
    await attach(t, ["b.pdf"], "And the keys");
    check(find.text("Have a look")).findsOne();
    check(sent(chat)).deepEquals(["a.pdf"]);
    gate.complete();
    await t.pumpAndSettle();
    check(sent(chat)).deepEquals(["a.pdf", "Have a look", "b.pdf"]);
    check(bar(t)).equals("");
  });

  testWidgets("files that fail return with what was typed since", (t) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await attach(t, ["a.pdf", "b.pdf"], "The lease");
    await t.enterText(find.byType(EditableText), "Still typing");
    await t.pump();
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(chat.network.chats[route]!.keys).deepEquals(["one", "two"]);
    check(composer(t).staged().map((f) => (f.file.name, f.caption)))
        .deepEquals([("a.pdf", "The lease\nStill typing"), ("b.pdf", "")]);
    check(find.text("Retry failed attachments")).findsOne();
    chat.code = null;
    await t.tap(find.text("Retry failed attachments"));
    await t.pumpAndSettle();
    check(sent(chat)).deepEquals(["a.pdf", "b.pdf", "a.pdf", "b.pdf"]);
    check(composer(t).staged()).isEmpty();
  });

  testWidgets("a file that fails waits for a voice note to leave the bar", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    final gate = Completer<void>();
    chat.hold = gate.future;
    await attach(t, ["a.pdf"], "The lease");
    composer(t).show(
      ComposerState(
        voice: VoiceDraft(file: pdf("voice.m4a"), durationMs: 4000),
      ),
    );
    await t.pump();
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(composer(t).staged().single.file.name).equals("voice.m4a");
    await t.tap(find.byTooltip("Discard voice note"));
    await t.pumpAndSettle();
    check(composer(t).staged().single)
        .has((f) => (f.file.name, f.caption), "file")
        .equals(("a.pdf", "The lease"));
  });

  testWidgets("a file that fails once its chat is closed is kept for it", (
    t,
  ) async {
    const drafts = MethodChannel("dev.petalnet.loom/media_drafts");
    final kept = <Object?, Object?>{};
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(drafts, (
      call,
    ) async {
      if (call.method == "load") return kept[call.arguments];
      final [Object? key, Object? value] = call.arguments as List<Object?>;
      kept[key] = value;
      return null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        drafts,
        null,
      ),
    );
    // Drafts are packed on another isolate, which needs real time to pass.
    MediaDrafts.reset();
    final String room = localRoomId(route, "account-a");
    Future<List<(String, String)>> saved() async {
      List<(String, String)>? files;
      unawaited(
        StagedDrafts.load(localApple, room).then(
          (draft) =>
              files = [for (final f in draft.items) (f.file.name, f.caption)],
        ),
      );
      for (var i = 0; i < 100 && files == null; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump();
      }
      return files!;
    }

    final chat = _Chat();
    await chat.open(t, stores: _Stores());
    final gate = Completer<void>();
    chat.hold = gate.future;
    await attach(t, ["a.pdf"], "The lease");
    await t.pumpWidget(const SizedBox());
    check(await saved()).isEmpty();
    chat.code = "offline";
    gate.complete();
    await t.pumpAndSettle();
    check(await saved()).deepEquals([("a.pdf", "The lease")]);
  });

  testWidgets("what the app was closed on is back in the bar", (t) async {
    const drafts = MethodChannel("dev.petalnet.loom/media_drafts");
    final kept = <String, Uint8List>{};
    var typed = false;
    var lost = false;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(drafts, (
      call,
    ) async {
      if (call.method == "load") return kept[call.arguments];
      final [Object? key, Object? value] = call.arguments as List<Object?>;
      if (value == null) {
        kept.remove(key);
      } else {
        kept[key! as String] = value as Uint8List;
      }
      // At no moment are the words in neither the draft nor the copy.
      final bool there = kept.values.any(
        (bytes) => latin1.decode(bytes).contains("Second thought"),
      );
      typed |= there;
      lost |= typed && !there;
      return null;
    });
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        drafts,
        null,
      ),
    );
    MediaDrafts.reset();
    var chat = _Chat(unsent: UnsentItems());
    await chat.open(t, stores: _Stores());
    chat.hold = Completer<void>().future;
    await write(t, "First thought");
    await t.enterText(find.byType(EditableText), "Second thought");
    await t.pump(const Duration(seconds: 1));
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    await write(t, "Third thought");
    await t.enterText(find.byType(EditableText), "Still typing");
    await t.pump(const Duration(seconds: 1));
    check(chat.calls).length.equals(1);
    check(typed).isTrue();
    check(lost).isFalse();

    // The phone closed the app: a new run starts from what was saved, before
    // the old one could tidy up.
    final Map<String, Uint8List> before = Map.of(kept);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    kept
      ..clear()
      ..addAll(before);
    MediaDrafts.reset();
    chat = _Chat(unsent: UnsentItems());
    await chat.open(t, stores: _Stores());
    check(bar(t)).equals("Second thought\nThird thought\nStill typing");
    // The one the worker had is in the chat, and says so.
    check(find.text("First thought")).findsOne();
    await t.pump(const Duration(seconds: 10));
    check(chat.calls).isEmpty();
  });

  group("an unsent draft", () {
    const drafts = MethodChannel("dev.petalnet.loom/media_drafts");
    late Map<String, Uint8List> kept;

    /// While set, nothing saved can be read.
    Completer<void>? reading;

    /// Whose saved drafts the phone fails to read.
    String? broken;

    /// Whether the phone has no room for a draft's words.
    late bool full;

    /// Drafts moved out of the way.
    late Map<String, Uint8List> aside;

    /// All that was saved, after each write.
    late List<Map<String, Uint8List>> states;
    setUp(() {
      states = [];
      aside = {};
      full = false;
      kept = {};
      reading = null;
      broken = null;
    });

    Future<_Chat> run(WidgetTester t, {bool fresh = false}) async {
      // The phone closed the app: what the old run does as it goes is lost.
      final Map<String, Uint8List> before = Map.of(kept);
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      kept
        ..clear()
        ..addAll(before);
      MediaDrafts.reset();
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(drafts, (
        call,
      ) async {
        if (call.method == "load") {
          await reading?.future;
          final key = call.arguments! as String;
          if ((jsonDecode(key) as List<Object?>)[1] == broken) {
            throw PlatformException(code: "draft_unavailable");
          }
          return kept[key];
        }
        final [Object? key, Object? value] = call.arguments as List<Object?>;
        if (full && value != null && "$key".contains(appleTextDrafts)) {
          throw PlatformException(code: "full");
        }
        if (call.method == "replace") {
          aside.putIfAbsent(key! as String, () => kept[key]!);
        }
        value == null
            ? kept.remove(key)
            : kept[key! as String] = value as Uint8List;
        states.add(Map.of(kept));
        return null;
      });
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          drafts,
          null,
        ),
      );
      final chat = _Chat(unsent: UnsentItems());
      if (fresh) chat.rows.clear();
      await chat.open(t, stores: _Stores());
      return chat;
    }

    /// Closed on two texts and a file behind a send with no answer, then
    /// opened again with what was saved still to be read.
    @Dependencies([Composer])
    Future<_Chat> closedOn(WidgetTester t, {bool file = false}) async {
      final _Chat chat = await run(t);
      chat.hold = Completer<void>().future;
      await write(t, "First thought");
      await write(t, "Second thought");
      await write(t, "Third thought");
      if (file) await attach(t, ["a.pdf"], "The lease");
      reading = Completer();
      return await run(t);
    }

    Future<void> read(WidgetTester t) async {
      reading!.complete();
      reading = null;
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
    }

    // The bar is saved a moment after each change, so what was saved last can
    // be behind what is sent.
    testWidgets("is one message, whenever the app closes after it is sent", (
      t,
    ) async {
      final _Chat chat = await run(t);
      chat.hold = Completer<void>().future;
      await write(t, "First thought");
      await t.enterText(find.byType(EditableText), "Teh keys");
      await t.pump(const Duration(seconds: 1));
      states.clear();
      await write(t, "The keys");
      await t.pump(const Duration(seconds: 1));
      final List<Map<String, Uint8List>> after = [
        for (final state in states)
          if (state.entries.any(
            (e) =>
                e.key.contains(":unsent") &&
                latin1.decode(e.value).contains("The keys"),
          ))
            state,
      ];
      check(after.length).isGreaterThan(1);
      for (final state in after) {
        kept = Map.of(state);
        await run(t);
        check(bar(t)).equals("The keys");
      }
    });

    testWidgets("that can't be saved is sent, and nothing says otherwise", (
      t,
    ) async {
      final _Chat chat = await run(t);
      full = true;
      await write(t, "On my way");
      await t.pump(const Duration(seconds: 1));
      check(chat.calls.map((c) => c["text"])).deepEquals(["On my way"]);
      check(bar(t)).equals("");
      check(find.text("Could not save this draft.")).findsNothing();
    });

    testWidgets("joins what was typed before it could be read", (t) async {
      await closedOn(t);
      check(bar(t)).equals("");
      await t.enterText(find.byType(EditableText), "Still typing");
      await t.pump(const Duration(seconds: 1));
      await read(t);
      check(bar(t)).equals("Second thought\nThird thought\nStill typing");
      await run(t);
      check(bar(t)).equals("Second thought\nThird thought\nStill typing");
    });

    testWidgets("comes back after an edit started before it was read", (
      t,
    ) async {
      await closedOn(t);
      await menu(t, "Mine");
      await tap(t, "Edit");
      await read(t);
      check(bar(t)).equals("Mine");
      await t.tap(find.byTooltip("Cancel edit"));
      await t.pumpAndSettle();
      check(bar(t)).equals("Second thought\nThird thought");
    });

    testWidgets("is kept when the chat is left before it was read", (t) async {
      await closedOn(t);
      await t.enterText(find.byType(EditableText), "Still typing");
      await t.pump(const Duration(seconds: 1));
      await t.pumpWidget(const SizedBox());
      await read(t);
      await run(t);
      check(bar(t)).equals("Second thought\nThird thought\nStill typing");
    });

    testWidgets("with files joins what was picked before it was read", (
      t,
    ) async {
      await closedOn(t, file: true);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.enterText(find.byType(EditableText), "The keys");
      await t.pump(const Duration(seconds: 1));
      await read(t);
      const lease = "Second thought\nThird thought\nThe lease";
      @Dependencies([Composer])
      List<(String, String)> staged() => [
        for (final f in composer(t).staged()) (f.file.name, f.caption),
      ];
      check(staged()).deepEquals([("b.pdf", "The keys"), ("a.pdf", lease)]);
      // Neither failed here, so nothing says so.
      check(find.text("Retry failed attachments")).findsNothing();
      await run(t);
      check(staged()).deepEquals([("b.pdf", "The keys"), ("a.pdf", lease)]);
    });

    testWidgets("keeps a file that failed while the bar was taken", (t) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await attach(t, ["a.pdf", "b.pdf"], "The lease");
      await menu(t, "Mine");
      await tap(t, "Edit");
      chat.code = "offline";
      gate.complete();
      await t.pumpAndSettle();
      check(bar(t)).equals("Mine");
      // Only the draft holds them now, and the app is closed on the edit.
      check(kept.keys.where((key) => key.contains(":unsent"))).isEmpty();
      await run(t);
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals([("a.pdf", "The lease\nFirst thought"), ("b.pdf", "")]);
    });

    /// Sends a file that isn't read until the answer is completed.
    @Dependencies([Composer])
    Future<Completer<void>> upload(
      WidgetTester t, [
      String name = "a.pdf",
    ]) async {
      final ready = Completer<void>();
      composer(t).addPhotos([_SlowFile(ready.future, name)]);
      await t.enterText(find.byType(EditableText), "The lease");
      await t.pump(const Duration(seconds: 1));
      await t.tap(find.byTooltip("Send message"));
      await t.pump(const Duration(seconds: 1));
      check(chatContainer(t).read(composerProvider).uploading).isTrue();
      return ready;
    }

    /// What is saved of the chat's messages, apart from its draft.
    Iterable<String> copies() => kept.keys.where(
      (key) =>
          key.contains(":unsent") &&
          key.contains(localRoomId(route, "account-a")),
    );

    /// Leaves the chat with someone new, then fails its first message.
    Future<void> failOnceLeft(WidgetTester t) async {
      final _Chat chat = await run(t, fresh: true);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      chat.code = "offline";
      // The draft it goes back to takes a while to read.
      reading = Completer();
      gate.complete();
      await t.pump(const Duration(seconds: 1));
      check(copies()).isNotEmpty();
      await read(t);
    }

    testWidgets("to someone new is found again if it failed once left", (
      t,
    ) async {
      await failOnceLeft(t);
      check(copies()).isEmpty();
      // More than one start later, too.
      for (var i = 0; i < 2; i++) {
        final _Chat chat = await run(t, fresh: true);
        // Listed because of what it holds, not because it is open.
        check(chat.network.waitingSince(route)).isNotNull();
        check(bar(t)).equals("First thought");
        check(chat.calls).isEmpty();
      }
    });

    testWidgets("is kept apart while the draft it goes to can't be read", (
      t,
    ) async {
      broken = appleTextDrafts;
      await failOnceLeft(t);
      check(copies()).isNotEmpty();
      broken = null;
      final _Chat chat = await run(t, fresh: true);
      check(chat.network.waitingSince(route)).isNotNull();
      check(bar(t)).equals("First thought");
      check(find.text("First thought")).findsOne();
      check(chat.calls).isEmpty();
    });

    testWidgets("is kept apart until its draft could be saved", (t) async {
      final _Chat chat = await run(t);
      chat.code = "offline";
      full = true;
      await write(t, "First thought");
      await t.pump(const Duration(seconds: 1));
      check(bar(t)).equals("First thought");
      check(copies()).isNotEmpty();
      full = false;
      await t.enterText(find.byType(EditableText), "First thought again");
      await t.pump(const Duration(seconds: 1));
      check(copies()).isEmpty();
      await run(t);
      check(bar(t)).equals("First thought again");
    });

    testWidgets("holds a text that failed while files were being sent", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await write(t, "Second thought");
      final Completer<void> ready = await upload(t);
      chat.code = "offline";
      gate.complete();
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      check(chatContainer(t).read(composerProvider).uploading).isTrue();
      // The network let go of them, so the draft has them already.
      check(kept.keys.where((key) => key.contains(":unsent"))).isEmpty();
      check(
        kept.entries
            .where((e) => e.key.contains(appleTextDrafts))
            .map((e) => latin1.decode(e.value)),
      ).single.contains("First thought\nSecond thought");
      chat.code = null;
      ready.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(sent(chat).last).equals("a.pdf");
      check(composer(t).staged()).isEmpty();
      check(bar(t)).equals("First thought\nSecond thought");
      await run(t);
      check(bar(t)).equals("First thought\nSecond thought");
    });

    testWidgets("is not lost when it is read while files are being sent", (
      t,
    ) async {
      final _Chat chat = await closedOn(t);
      final Completer<void> ready = await upload(t);
      await read(t);
      ready.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(sent(chat)).deepEquals(["a.pdf"]);
      check(bar(t)).equals("Second thought\nThird thought");
      await run(t);
      check(bar(t)).equals("Second thought\nThird thought");
    });

    testWidgets("outlives a visit during which it can't be read", (t) async {
      await closedOn(t);
      await read(t);
      broken = appleTextDrafts;
      await run(t);
      check(bar(t)).equals("");
      check(find.text("Could not restore this draft.")).findsOne();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      broken = null;
      await run(t);
      check(bar(t)).equals("Second thought\nThird thought");
    });

    testWidgets("joins what was typed once it can be read again", (t) async {
      await closedOn(t);
      await read(t);
      broken = appleTextDrafts;
      await run(t);
      await t.enterText(find.byType(EditableText), "Still");
      await t.pump(const Duration(seconds: 1));
      check(bar(t)).equals("Still");
      broken = null;
      await t.enterText(find.byType(EditableText), "Still typing");
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      const all = "Second thought\nThird thought\nStill typing";
      check(bar(t)).equals(all);
      check(find.text("Could not restore this draft.")).findsNothing();
      await t.pump(const Duration(seconds: 1));
      await run(t);
      check(bar(t)).equals(all);
    });

    testWidgets("with files outlives a visit during which it can't be read", (
      t,
    ) async {
      await closedOn(t, file: true);
      await read(t);
      broken = localApple;
      await run(t);
      check(composer(t).staged()).isEmpty();
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pumpAndSettle();
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
      broken = null;
      await run(t);
      const lease = "Second thought\nThird thought\nThe lease";
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals([("a.pdf", lease)]);
      // Picked while they can't be read, it joins them once they can.
      broken = localApple;
      await run(t);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pumpAndSettle();
      broken = null;
      await t.enterText(find.byType(EditableText), "The keys");
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      final both = [("b.pdf", "The keys"), ("a.pdf", lease)];
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals(both);
      await run(t);
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals(both);
      check(aside).isEmpty();
    });

    /// Damages every saved draft of [use], as losing its key does.
    void damage(String use) {
      for (final String key in kept.keys.toList()) {
        if ((jsonDecode(key) as List<Object?>)[1] == use) {
          kept[key] = Uint8List.fromList([0]);
        }
      }
    }

    testWidgets("that can never be read makes way for what is typed", (
      t,
    ) async {
      await run(t);
      await t.enterText(find.byType(EditableText), "Before");
      await t.pump(const Duration(seconds: 1));
      damage(appleTextDrafts);
      await run(t);
      check(find.text("Could not restore this draft.")).findsOne();
      await t.enterText(find.byType(EditableText), "After");
      await t.pump(const Duration(seconds: 1));
      check(aside.values).single.deepEquals([0]);
      await run(t);
      check(bar(t)).equals("After");
    });

    testWidgets("that can never be read makes way when the chat is left", (
      t,
    ) async {
      await run(t);
      await t.enterText(find.byType(EditableText), "Before");
      await t.pump(const Duration(seconds: 1));
      damage(appleTextDrafts);
      await run(t);
      await t.enterText(find.byType(EditableText), "After");
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      await run(t);
      check(bar(t)).equals("After");
      check(aside).length.equals(1);
    });

    testWidgets("with files that can never be read makes way for others", (
      t,
    ) async {
      @Dependencies([Composer])
      List<String> names() => [
        for (final f in composer(t).staged()) f.file.name,
      ];
      await run(t);
      composer(t).addPhotos([pdf("a.pdf")]);
      await t.pump(const Duration(seconds: 1));
      damage(localApple);
      await run(t);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pump();
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
      await run(t);
      check(names()).deepEquals(["b.pdf"]);
      damage(localApple);
      await run(t);
      composer(t).addPhotos([pdf("c.pdf")]);
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await run(t);
      check(names()).deepEquals(["c.pdf"]);
    });

    /// Leaves the chat, does [meanwhile], and opens it again in the same run.
    Future<void> reopen(
      WidgetTester t, [
      FutureOr<void> Function()? meanwhile,
    ]) async {
      final Conversation page = t.widget(find.byType(Conversation));
      final NavigatorState navigator = t.state(find.byType(Navigator).first);
      // The inbox stays under the chat, and goes on following the rooms.
      final ProviderContainer app = ProviderScope.containerOf(
        navigator.context,
      );
      final ProviderSubscription<Object?> inbox = app.listen(
        unifiedRoomsProvider(app.read(currentSessionProvider)),
        (_, _) {},
      );
      navigator.pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const SizedBox()),
      );
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(find.byType(Conversation)).findsNothing();
      await meanwhile?.call();
      navigator.pushReplacement(MaterialPageRoute<void>(builder: (_) => page));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      inbox.close();
    }

    /// Opens the chat a second time over itself, and returns what closes it.
    Future<Future<void> Function()> over(WidgetTester t) async {
      final Conversation page = t.widget(find.byType(Conversation));
      final NavigatorState navigator = t.state(find.byType(Navigator).first);
      final route = MaterialPageRoute<void>(builder: (_) => page);
      navigator.push(route).ignore();
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      return () async {
        navigator.pop();
        await t.pumpAndSettle();
        await t.pump(const Duration(seconds: 1));
      };
    }

    testWidgets("outlives a brief failure as the chat is left", (t) async {
      await run(t);
      await t.enterText(find.byType(EditableText), "Before");
      await t.pump(const Duration(seconds: 1));
      broken = appleTextDrafts;
      await run(t);
      await t.enterText(find.byType(EditableText), "After");
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      await reopen(t, () => broken = null);
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      check(aside).isEmpty();
      check(bar(t)).equals("Before\nAfter");
      await run(t);
      check(bar(t)).equals("Before\nAfter");
    });

    testWidgets("with files outlives a brief failure as the chat is left", (
      t,
    ) async {
      await run(t);
      composer(t).addPhotos([pdf("a.pdf")]);
      await t.pump(const Duration(seconds: 1));
      broken = localApple;
      await run(t);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pump(const Duration(seconds: 1));
      await reopen(t, () => broken = null);
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      check(aside).isEmpty();
      check(composer(t).staged().map((f) => f.file.name))
          .deepEquals(["a.pdf", "b.pdf"]);
    });

    testWidgets("typed as saving fails is saved once the phone can", (t) async {
      await run(t);
      await t.enterText(find.byType(EditableText), "After");
      full = true;
      await reopen(t, () => full = false);
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      check(bar(t)).equals("After");
    });

    testWidgets("leaves out files a closed bar is still sending", (t) async {
      final _Chat chat = await run(t);
      final Completer<void> ready = await upload(t);
      await reopen(t);
      check(composer(t).staged()).isEmpty();
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pump(const Duration(seconds: 1));
      // Closed on it, the app has them both.
      final Map<String, Uint8List> midway = Map.of(kept);
      await reopen(t);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["b.pdf"]);
      ready.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(sent(chat)).deepEquals(["a.pdf"]);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["b.pdf"]);
      await reopen(t);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["b.pdf"]);
      await run(t);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["b.pdf"]);
      kept = midway;
      await run(t);
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals([("a.pdf", "The lease"), ("b.pdf", "")]);
    });

    testWidgets("gets a file that can't go out back once", (t) async {
      final _Chat chat = await run(t);
      final Completer<void> ready = await upload(t);
      await reopen(t);
      check(composer(t).staged()).isEmpty();
      chat.code = "offline";
      ready.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals([("a.pdf", "The lease")]);
      check(kept.keys.where((key) => key.contains(":unsent"))).isEmpty();
      await reopen(t);
      check(composer(t).staged()).length.equals(1);
      await run(t);
      check(composer(t).staged()).length.equals(1);
    });

    testWidgets("comes back once when its file can't be read to send", (
      t,
    ) async {
      await run(t);
      final Completer<void> ready = await upload(t);
      await reopen(t);
      ready.completeError(StateError("gone"));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(composer(t).staged()).length.equals(1);
      await reopen(t);
      check(composer(t).staged()).length.equals(1);
    });

    testWidgets("keeps a returned file's copy until the draft has it", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await attach(t, ["a.pdf"], "The lease");
      await reopen(t, () => broken = localApple);
      chat.code = "offline";
      gate.complete();
      await t.pump(const Duration(seconds: 1));
      await t.pump(const Duration(seconds: 1));
      check(copies()).isNotEmpty();
      broken = null;
      for (var i = 0; i < 4; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      check(copies()).isEmpty();
      check(composer(t).staged().map((f) => (f.file.name, f.caption)))
          .deepEquals([("a.pdf", "The lease")]);
      await run(t);
      check(composer(t).staged()).length.equals(1);
    });

    testWidgets("in a second bar on the chat goes to the first as it closes", (
      t,
    ) async {
      final _Chat chat = await run(t);
      // Sent underneath, and returned while the other is open.
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      Future<void> Function() back = await over(t);
      chat.code = "offline";
      gate.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(bar(t)).equals("First thought");
      await back();
      check(bar(t)).equals("First thought");
      // Emptied in the other, it is empty in both.
      back = await over(t);
      await t.enterText(find.byType(EditableText), "");
      composer(t).addPhotos([pdf("a.pdf")]);
      await t.pump(const Duration(seconds: 1));
      await back();
      check(bar(t)).equals("");
      check(composer(t).staged()).length.equals(1);
      await run(t);
      check(bar(t)).equals("");
      check(composer(t).staged()).length.equals(1);
    });

    testWidgets("keeps files picked before a closed bar's were sent", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final Completer<void> ready = await upload(t);
      await reopen(t);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pump(const Duration(seconds: 1));
      await reopen(t, ready.complete);
      check(sent(chat)).deepEquals(["a.pdf"]);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["b.pdf"]);
      // Closed as the file goes out, with none open to say so.
      final Completer<void> again = await upload(t, "c.pdf");
      await reopen(t);
      composer(t).addPhotos([pdf("d.pdf")]);
      await t.pump(const Duration(seconds: 1));
      await reopen(t, () async {
        again.complete();
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
        check(sent(chat)).deepEquals(["a.pdf", "b.pdf", "c.pdf"]);
      });
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["d.pdf"]);
    });

    testWidgets("returned to a chat that is closed outlives other files sent", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await attach(t, ["a.pdf"], "The lease");
      final Completer<void> ready = await upload(t, "b.pdf");
      await reopen(t, () async {
        chat.code = "offline";
        gate.complete();
        await t.pump(const Duration(seconds: 1));
        chat.code = null;
        ready.complete();
        await t.pump(const Duration(seconds: 1));
        await t.pump(const Duration(seconds: 1));
      });
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["a.pdf"]);
      await run(t);
      check(composer(t).staged().map((f) => f.file.name)).deepEquals(["a.pdf"]);
    });

    testWidgets("returned while the phone can't save joins what was typed", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await t.enterText(find.byType(EditableText), "Later");
      full = true;
      await reopen(t, () {
        chat.code = "offline";
        gate.complete();
        full = false;
      });
      for (var i = 0; i < 6; i++) {
        await t.pump(const Duration(seconds: 1));
      }
      check(bar(t)).equals("First thought\nLater");
      await run(t);
      check(bar(t)).equals("First thought\nLater");
    });

    testWidgets("goes to the bar on top when one under it can't send", (
      t,
    ) async {
      await run(t);
      final Completer<void> ready = await upload(t);
      final Future<void> Function() back = await over(t);
      check(composer(t).staged()).isEmpty();
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.pump(const Duration(seconds: 1));
      final Map<String, Uint8List> midway = Map.of(kept);
      ready.completeError(StateError("gone"));
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      check(composer(t).staged().map((f) => f.file.name))
          .deepEquals(["b.pdf", "a.pdf"]);
      await back();
      check(composer(t).staged().map((f) => f.file.name))
          .deepEquals(["b.pdf", "a.pdf"]);
      kept = midway;
      await run(t);
      check(composer(t).staged().map((f) => f.file.name))
          .deepEquals(["a.pdf", "b.pdf"]);
    });

    testWidgets("reaches the chat opened again since it was sent", (t) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await write(t, "Second thought");
      await reopen(t);
      check(bar(t)).equals("");
      await t.enterText(find.byType(EditableText), "Still typing");
      await t.pump(const Duration(seconds: 1));
      chat.code = "offline";
      gate.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      const all = "First thought\nSecond thought\nStill typing";
      check(bar(t)).equals(all);
      check(copies()).isEmpty();
      await reopen(t);
      check(bar(t)).equals(all);
      await run(t);
      check(bar(t)).equals(all);
      check(sent(chat)).deepEquals(["First thought", "Second thought"]);
    });

    testWidgets("is not saved over by a chat opened as it comes back", (
      t,
    ) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await write(t, "First thought");
      await reopen(t, () {
        chat.code = "offline";
        reading = Completer();
        gate.complete();
        Timer(const Duration(milliseconds: 500), () => reading!.complete());
      });
      check(bar(t)).equals("First thought");
      await reopen(t);
      check(bar(t)).equals("First thought");
      await run(t);
      check(bar(t)).equals("First thought");
    });

    testWidgets("with a file reaches the chat opened again since", (t) async {
      final _Chat chat = await run(t);
      final gate = Completer<void>();
      chat.hold = gate.future;
      await attach(t, ["a.pdf"], "The lease");
      await reopen(t);
      composer(t).addPhotos([pdf("b.pdf")]);
      await t.enterText(find.byType(EditableText), "The keys");
      await t.pump(const Duration(seconds: 1));
      chat.code = "offline";
      gate.complete();
      await t.pumpAndSettle();
      await t.pump(const Duration(seconds: 1));
      final both = [("b.pdf", "The keys"), ("a.pdf", "The lease")];
      @Dependencies([Composer])
      List<(String, String)> staged() => [
        for (final f in composer(t).staged()) (f.file.name, f.caption),
      ];
      check(staged()).deepEquals(both);
      await reopen(t);
      check(staged()).deepEquals(both);
      check(sent(chat)).deepEquals(["a.pdf"]);
    });
  });

  testWidgets("restored history is never presented as an uncertain send", (
    t,
  ) async {
    final chat = _Chat();
    chat.rows.first.addAll({
      "restored": true,
      "status": "historical",
      "actionable": false,
    });
    await chat.open(t);
    check(find.textContaining("Unconfirmed")).findsNothing();
    await tap(t, "Mine");
    check(find.textContaining("unconfirmed")).findsNothing();
    await menu(t, "Mine");
    check(find.text("Edit")).findsNothing();
    check(chat.calls).isEmpty();
  });

  testWidgets(
    "iMessage uses Loom's chat controls, and a tap opens nothing under a bubble",
    (t) async {
      final chat = _Chat();
      await chat.open(t);
      check(find.byType(TimelineDivider)).findsOne();
      check(find.byType(SwipeToReply)).findsExactly(2);
      check(find.byTooltip("Call")).findsOne();
      check(find.byTooltip("More options")).findsOne();
      await t.tap(find.byTooltip("More options"));
      await t.pumpAndSettle();
      check(find.text("Contact info")).findsNothing();
      check(find.text("Shared media")).findsOne();
      check(find.text("Ghost Mode")).findsOne();
      check(find.text("Chat settings")).findsOne();
      await t.tapAt(const Offset(10, 10));
      await t.pumpAndSettle();
      check(find.text("Message")).findsOne();
      check(find.textContaining("Submitted")).findsNothing();
      // #400: times come from a sideways swipe, never a tap.
      final Rect before = t.getRect(find.text("Mine"));
      await tap(t, "Mine");
      await t.pump(const Duration(milliseconds: 400));
      // What became of it waits with its time, past the edge.
      check(find.textContaining("Sent").hitTestable()).findsNothing();
      check(t.getRect(find.text("Mine"))).equals(before);
      check(chat.calls).isEmpty();
    },
  );

  testWidgets(
    "reply targets the selected incoming message and original route",
    (t) async {
      final chat = _Chat();
      await chat.open(t);
      await menu(t, "Theirs");
      check(find.text("Edit")).findsNothing();
      check(find.text("Undo send")).findsNothing();
      await tap(t, "Reply");
      check(find.byTooltip("Cancel reply")).findsOne();
      await t.enterText(find.byType(EditableText), "Reply body");
      await t.pump();
      await t.tap(find.byTooltip("Send message"));
      await t.pumpAndSettle();
      final Wire call = chat.calls.single;
      check(call["type"]).equals("send");
      check(call["sender"]).equals(route.sender);
      check(call["recipient"]).equals(route.peer);
      check(call["replyTo"]).equals("two");
      check(call["text"]).equals("Reply body");
      check(find.byTooltip("Cancel reply")).findsNothing();
    },
  );

  testWidgets(
    "holding a shared tapback shows both people without changing it",
    (t) async {
      final chat = _Chat();
      chat.rows.last["reactions"] = {
        route.sender: "heart",
        route.peer: "heart",
      };
      await chat.open(t);
      await menu(t, "❤️");
      // Your own row is a person like any other, by your account's name,
      // never the word "You" (#401).
      check(find.text("You")).findsNothing();
      check(find.text("avery")).findsOne();
      check(find.text("+14155550123")).findsOne();
      check(find.text("Reply")).findsNothing();
      check(chat.calls).isEmpty();
    },
  );

  testWidgets("holding a restored tapback shows only that emoji’s sender", (
    t,
  ) async {
    final chat = _Chat();
    chat.rows.last["actionable"] = false;
    chat.rows.last["reactions"] = {route.sender: "heart", route.peer: "like"};
    await chat.open(t);
    await menu(t, "👍");
    check(find.text("+14155550123")).findsOne();
    check(find.text("You")).findsNothing();
    check(chat.calls).isEmpty();
  });

  testWidgets(
    "double tap adds love once without re-toggling on a stale snapshot",
    (t) async {
      final chat = _Chat();
      await chat.open(t);
      for (var pair = 0; pair < 2; pair++) {
        await t.tap(find.text("Theirs"));
        await t.pump(const Duration(milliseconds: 80));
        await t.tap(find.text("Theirs"));
        await t.pumpAndSettle();
      }
      check(chat.calls.single["reaction"]).equals("heart");
      check(chat.calls.single["enable"]).equals(true);
    },
  );

  testWidgets(
    "double tap offers choices before replacing an existing tapback",
    (t) async {
      final chat = _Chat();
      chat.rows.last["reactions"] = {route.sender: "like"};
      await chat.open(t);
      await t.tap(find.text("Theirs"));
      await t.pump(const Duration(milliseconds: 80));
      await t.tap(find.text("Theirs"));
      await t.pumpAndSettle();
      check(find.byType(Dialog)).findsOne();
      check(chat.calls).isEmpty();
    },
  );

  testWidgets(
    "tapback toggles by own handle and uncertain changes never retry",
    (t) async {
      final chat = _Chat();
      chat.rows.last["reactions"] = {route.sender: "heart"};
      await chat.open(t);
      await menu(t, "Theirs");
      chat.code = "send_uncertain";
      await t.tap(find.text("❤️").last);
      await t.pumpAndSettle();
      final Wire call = chat.calls.single;
      check(call["type"]).equals("reaction");
      check(call["targetId"]).equals("two");
      check(call["reaction"]).equals("heart");
      check(call["enable"]).equals(false);
      check(find.textContaining("Reaction not confirmed")).findsOne();
      await t.pump(const Duration(seconds: 10));
      check(chat.calls).length.equals(1);
    },
  );

  testWidgets("edit preserves the composer, and unsend requires confirmation", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    await t.enterText(find.byType(EditableText), "Unrelated draft");
    await menu(t, "Mine");
    await tap(t, "Edit");
    await t.enterText(find.byType(EditableText), "Revised");
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    check(chat.calls.single["text"]).equals("Revised");
    check(chat.calls.single["targetId"]).equals("one");
    check(find.text("Unrelated draft")).findsOne();
    await menu(t, "Mine");
    await tap(t, "Delete");
    await tap(t, "Cancel");
    check(chat.calls).length.equals(1);
    await menu(t, "Mine");
    await tap(t, "Delete");
    await tap(t, "Delete");
    check(chat.calls.last["type"]).equals("unsend");
    check(chat.calls.last["id"]).not((it) => it.equals(chat.calls.first["id"]));
    check(chat.calls.last["targetId"]).equals("one");
  });

  testWidgets("an edit sent twice while it waits goes out once", (t) async {
    final chat = _Chat();
    await chat.open(t);
    await t.enterText(find.byType(EditableText), "Unrelated draft");
    await menu(t, "Mine");
    await tap(t, "Edit");
    final gate = Completer<void>();
    chat.hold = gate.future;
    await t.enterText(find.byType(EditableText), "Revised");
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    await t.tap(find.byTooltip("Send message"));
    await t.pump();
    gate.complete();
    await t.pumpAndSettle();
    check(chat.calls.map((c) => c["type"])).deepEquals(["edit"]);
    check(bar(t)).equals("Unrelated draft");
  });

  testWidgets("a refused edit can be sent again", (t) async {
    final chat = _Chat();
    await chat.open(t);
    await menu(t, "Mine");
    await tap(t, "Edit");
    chat.code = "offline";
    await write(t, "Revised");
    check(find.textContaining("Edit not confirmed")).findsOne();
    check(bar(t)).equals("Revised");
    chat.code = null;
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    check(chat.calls.map((c) => c["type"])).deepEquals(["edit", "edit"]);
    check(bar(t)).equals("");
  });

  testWidgets("an edit's late answer leaves the edit started since alone", (
    t,
  ) async {
    final chat = _Chat();
    chat.rows.add({...chat.rows.first, "id": "three", "text": "Also mine"});
    await chat.open(t);
    await t.enterText(find.byType(EditableText), "Unrelated draft");
    await menu(t, "Mine");
    await tap(t, "Edit");
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "Revised");
    await t.tap(find.byTooltip("Cancel edit"));
    await t.pumpAndSettle();
    await menu(t, "Also mine");
    await tap(t, "Edit");
    await t.enterText(find.byType(EditableText), "Another");
    gate.complete();
    await t.pumpAndSettle();
    check(bar(t)).equals("Another");
    chat.hold = null;
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    check(chat.calls.map((c) => (c["targetId"], c["text"])))
        .deepEquals([("one", "Revised"), ("three", "Another")]);
    check(bar(t)).equals("Unrelated draft");
  });

  testWidgets("words changed while an edit waits stay to be sent", (t) async {
    final chat = _Chat();
    await chat.open(t);
    await menu(t, "Mine");
    await tap(t, "Edit");
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "Revised");
    await t.enterText(find.byType(EditableText), "Revised again");
    gate.complete();
    await t.pumpAndSettle();
    check(bar(t)).equals("Revised again");
    chat.hold = null;
    await t.tap(find.byTooltip("Send message"));
    await t.pumpAndSettle();
    check(chat.calls.map((c) => c["text"]))
        .deepEquals(["Revised", "Revised again"]);
    check(bar(t)).equals("");
  });

  testWidgets("an edit on its way shows, and other words can follow it", (
    t,
  ) async {
    final chat = _Chat();
    await chat.open(t);
    VoidCallback? button() => t
        .widget<IconButton>(
          find.ancestor(
            of: find.byTooltip("Send message"),
            matching: find.byType(IconButton),
          ),
        )
        .onPressed;
    final Finder saving = find.bySemanticsLabel(RegExp("Saving edit"));
    await menu(t, "Mine");
    await tap(t, "Edit");
    check(saving).findsNothing();
    final gate = Completer<void>();
    chat.hold = gate.future;
    await write(t, "Revised");
    check(saving).findsOne();
    check(button()).isNull();
    await t.enterText(find.byType(EditableText), "Revised again");
    await t.pump();
    check(button()).isNotNull();
    await write(t, "Revised again");
    check(button()).isNull();
    // Back to how it was, which the first edit is about to change.
    await write(t, "Mine");
    check(chat.calls.map((c) => c["text"])).deepEquals(["Revised"]);
    gate.complete();
    await t.pumpAndSettle();
    check(chat.calls.map((c) => c["text"]))
        .deepEquals(["Revised", "Revised again", "Mine"]);
    check(saving).findsNothing();
    check(bar(t)).equals("");
    check(find.textContaining("Edit not confirmed")).findsNothing();
  });

  testWidgets(
    "account switch and history clear remove old messages only on success",
    (t) async {
      final chat = _Chat();
      await chat.open(t);
      chat.rows.removeLast();
      await chat.network.request("poll");
      check(canRespond(chat.network.chats[route]?["two"])).isFalse();
      chat
        ..code = "history_unavailable"
        ..unavailable = true;
      await chat.network.request("clearHistory");
      await t.pump();
      check(chat.network.chats[route]!).length.equals(2);
      check(chat.network.state["historyUnavailable"]).equals(true);
      chat
        ..code = null
        ..unavailable = false;
      await chat.network.request("clearHistory");
      check(chat.network.chats).isEmpty();
      chat.scope = "account-b";
      await chat.network.request("poll");
      await t.pumpAndSettle();
      check(find.text("Theirs")).findsNothing();
    },
  );
}
