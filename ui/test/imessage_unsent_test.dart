import "dart:async";
import "dart:convert";

import "package:checks/checks.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:loom_ui_shell/src/features/media/data/media_drafts.dart";
import "package:loom_ui_shell/src/features/media/data/staged_drafts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/contacts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/drafts.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/network.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/unsent.dart";

const Direct route = (
  sender: "mailto:me@example.org",
  peer: "tel:+14155550123",
);
const Direct other = (
  sender: "mailto:me@example.org",
  peer: "tel:+14155550188",
);

/// Loom closed by the phone while iMessages wait to go out (#447). Each
/// start here is a new run of the app: the one before it is dropped as it
/// was, with the worker still to answer.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final TestDefaultBinaryMessenger messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const local = "local:imessage";
  late String scope;
  final String room = localRoomId(route, "a" * 32);

  /// The phone's encrypted store, by the owner, room and use of each draft.
  late Map<String, Uint8List> storage;

  /// What was moved out of the way there.
  late Map<String, Uint8List> aside;

  /// Whether the store turns a write away.
  late bool Function(String key) full;

  /// Whether the phone can't get at a saved draft for now.
  late bool Function(String key) broken;
  late List<Wire> rows;
  late List<String> asked;

  /// While set, the worker takes a message and never answers.
  late bool silent;

  /// While set, a poll waits for it.
  Completer<void>? polling;
  late String? code;

  Future<OpenBubblesNetwork> start() async {
    MediaDrafts.reset();
    final network = OpenBubblesNetwork(unsent: UnsentItems());
    addTearDown(network.dispose);
    await network.request("restore");
    return network;
  }

  /// Every draft operation asked for so far has finished.
  Future<void> saved() async {
    await pumpEventQueue();
    await MediaDrafts.load(local, "local:imessage:none");
  }

  Future<(String, String?)> text([Direct chat = route]) async {
    final AppleDraft draft = await loadAppleDraft(localRoomId(chat, scope));
    return (draft.text, draft.reply);
  }

  Future<List<(String, String)>> files() async => [
    for (final item in (await StagedDrafts.load(local, room)).items)
      (item.file.name, item.caption),
  ];

  /// The keys of saved messages, without their drafts.
  Iterable<String> copies() => storage.keys.where((k) => k.contains(":unsent"));

  Future<bool> photo(
    OpenBubblesNetwork network,
    String name, {
    String caption = "",
    int size = 3,
  }) => network.sendMedia(
    route,
    Uint8List(size),
    name: name,
    mime: "image/jpeg",
    caption: caption,
  );

  setUp(() {
    scope = "a" * 32;
    storage = {};
    aside = {};
    full = (_) => false;
    broken = (_) => false;
    rows = [
      {
        "id": "theirs",
        "mine": false,
        "sender": route.peer,
        "recipient": route.sender,
        "text": "Shall we?",
        "time": 1,
        "status": "received",
        "actionable": true,
      },
    ];
    asked = [];
    silent = false;
    polling = null;
    code = null;
    final handlers = <String, Future<Object?> Function(MethodCall)>{
      "media_drafts": (call) async {
        if (call.method == "load") {
          if (broken("${call.arguments}")) {
            throw PlatformException(code: "draft_unavailable");
          }
          return storage[call.arguments];
        }
        final [Object? key, Object? value] = call.arguments as List<Object?>;
        if (value == null) {
          storage.remove(key);
        } else {
          if (full(key! as String)) throw PlatformException(code: "full");
          if (call.method == "replace") {
            aside.putIfAbsent(key as String, () => storage[key]!);
          }
          storage[key as String] = value as Uint8List;
        }
        return null;
      },
      "local_imessage": (call) async {
        if (call.method == "signOut") {
          for (final drafts in [storage, aside]) {
            drafts.removeWhere((key, _) => key.contains(local));
          }
          return true;
        }
        if (call.method != "request") return false;
        final cmd = jsonDecode(call.arguments as String) as Wire;
        if (cmd["op"] == "stage") {
          final int length = base64Decode(cmd["data"]! as String).length;
          return jsonEncode({"offset": (cmd["offset"]! as int) + length});
        }
        if (cmd["type"] case "send" || "sendMedia") {
          asked.add((cmd["text"] ?? cmd["name"])! as String);
          if (silent) await Completer<void>().future;
          if (code == null) {
            rows.add({
              "id": cmd["id"],
              "mine": true,
              "sender": cmd["sender"],
              "recipient": cmd["recipient"],
              "text": cmd["text"] ?? cmd["caption"],
              "time": 5,
              "status": "submitted",
              "actionable": true,
            });
          }
        }
        if (cmd["type"] == "poll") await polling?.future;
        if (cmd["type"] == "clearHistory") rows.clear();
        return jsonEncode({
          "stage": "registered",
          "connected": true,
          "historyScope": scope,
          "handles": [route.sender],
          "messages": rows,
          if (cmd["type"] != "poll") "errorCode": ?code,
        });
      },
      "imessage_alerts": (_) async => {"background": false},
      "openbubbles_history": (_) async => null,
    };
    for (final MapEntry(:key, :value) in handlers.entries) {
      final channel = MethodChannel("dev.petalnet.loom/$key");
      messenger.setMockMethodCallHandler(channel, value);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    }
  });

  test(
    "what never reached the worker returns to the draft, in order",
    () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      unawaited(before.send(route, "Two"));
      unawaited(before.send(route, "Three"));
      unawaited(photo(before, "garden.jpg", caption: "The beds"));
      await saveAppleDraft(room, "Typed since", null);
      await saved();
      check(asked).deepEquals(["One"]);

      final OpenBubblesNetwork after = await start();
      await after.recoverUnsent(route);
      check(await files())
          .deepEquals([("garden.jpg", "Two\nThree\nThe beds\nTyped since")]);
      check(await text()).equals(("", null));
      // Nothing is sent by itself, then or later.
      await after.request("poll");
      await after.recoverUnsent(route);
      check(asked).deepEquals(["One"]);

      // It is a draft like any other now, so another start adds nothing to it.
      final OpenBubblesNetwork third = await start();
      await third.recoverUnsent(route);
      check(await files()).length.equals(1);
      check((await files()).single.$2)
          .equals("Two\nThree\nThe beds\nTyped since");
    },
  );

  test("words alone go above the draft's, with the reply they had", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    unawaited(before.send(route, "One"));
    unawaited(before.send(route, "Two", replyTo: "theirs"));
    unawaited(before.send(other, "Elsewhere"));
    await saveAppleDraft(room, "Typed since", null);
    await saved();

    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await text()).equals(("Two\nTyped since", "theirs"));
    // Each chat gets back its own.
    await after.recoverUnsent(other);
    check(await text(other)).equals(("Elsewhere", null));
  });

  DraftItem lease(String caption) => (
    id: "a",
    name: "a.pdf",
    mime: "application/pdf",
    bytes: Uint8List(2),
    caption: caption,
    voiceMs: null,
    voiceBars: null,
  );

  // The phone keeps the message and clears the bar in two saves, and puts it
  // back in two. The app can be closed between them.
  group("a message is back once", () {
    test("when the bar was not cleared yet", () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      await saveAppleDraft(room, "Two ", "theirs");
      unawaited(before.send(route, "Two", replyTo: "theirs"));
      await saved();
      check(await text()).equals(("Two ", "theirs"));
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("Two", "theirs"));
      // And after another start.
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("Two", "theirs"));
    });

    test("when it was with the worker as well", () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      await saveAppleDraft(room, "One", null);
      unawaited(before.send(route, "One"));
      await saved();
      final OpenBubblesNetwork after = await start();
      await after.recoverUnsent(route);
      // The chat shows it as unconfirmed.
      check(after.chats[route]!.values.last["text"]).equals("One");
      check(await text()).equals(("", null));
    });

    test("but not for the same words written again", () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      await saveAppleDraft(room, "Ha", null);
      unawaited(before.send(route, "Ha"));
      await saveAppleDraft(room, "", null);
      await saveAppleDraft(room, "Ha", null);
      await saved();
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("Ha\nHa", null));
    });

    test("and with a draft that only begins like it", () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      // Still being read for the bar as the other was sent.
      await saveAppleDraft(room, "ok", null);
      unawaited(before.send(route, "ok, on my way"));
      await saved();
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("ok, on my way\nok", null));
    });

    test("when it was refused and is with a staged file", () async {
      final OpenBubblesNetwork before = await start();
      code = "offline";
      // No draft was saved before it.
      check(await before.send(route, "One")).isFalse();
      await MediaDrafts.save(local, room, [lease("One\nThe lease")]);
      await saved();
      code = null;
      await (await start()).recoverUnsent(route);
      check(await files()).deepEquals([("a.pdf", "One\nThe lease")]);
    });

    test("and never without what else is in the bar", () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      // Sent from somewhere else, with other words in the bar.
      await saveAppleDraft(room, "Bring the keys", null);
      unawaited(before.send(route, "On my way"));
      await saved();
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("On my way\nBring the keys", null));
    });

    for (final staged in [false, true]) {
      test("when closed after any save of putting it back, "
          "${staged ? "with a file staged" : "alone"}", () async {
        final OpenBubblesNetwork before = await start();
        silent = true;
        unawaited(before.send(route, "One"));
        unawaited(before.send(route, "Ha"));
        unawaited(before.send(route, "Ha"));
        await saveAppleDraft(room, "Ha", null);
        if (staged) {
          await MediaDrafts.save(local, room, [lease("The lease")]);
        }
        await saved();
        final kept = Map<String, Uint8List>.of(storage);
        Future<(List<(String, String)>, (String, String?))> found() async =>
            (await files(), await text());

        // Every state the store goes through, one write at a time.
        final states = <Map<String, Uint8List>>[];
        full = (_) {
          states.add(Map.of(storage));
          return false;
        };
        await (await start()).recoverUnsent(route);
        await saved();
        full = (_) => false;
        final (List<(String, String)> once, (String, String?) words) =
            await found();
        check([for (final (_, caption) in once) caption, words.$1]).any(
          (it) => it.equals(staged ? "Ha\nHa\nHa\nThe lease" : "Ha\nHa\nHa"),
        );
        check(states.length).isGreaterThan(1);
        for (final state in [kept, ...states]) {
          storage = Map.of(state);
          await (await start()).recoverUnsent(route);
          check(await files()).deepEquals(once);
          check(await text()).equals(words);
        }
      });
    }

    test("when it was refused and is in the bar again", () async {
      final OpenBubblesNetwork before = await start();
      code = "offline";
      check(await before.send(route, "One")).isFalse();
      // Closed before the copy could go.
      await saveAppleDraft(room, "One\nTyped since", null);
      await saved();
      code = null;
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("One\nTyped since", null));
    });

    test("when two of the same were refused and one is back", () async {
      final OpenBubblesNetwork before = await start();
      code = "offline";
      check(await before.send(route, "Ha")).isFalse();
      check(await before.send(route, "Ha")).isFalse();
      await saveAppleDraft(room, "Ha", null);
      await saved();
      code = null;
      await (await start()).recoverUnsent(route);
      check(await text()).equals(("Ha\nHa", null));
    });
  });

  test("words join the caption of files already staged", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    unawaited(before.send(route, "One"));
    unawaited(before.send(route, "Two"));
    await MediaDrafts.save(local, room, [
      (
        id: "a",
        name: "a.pdf",
        mime: "application/pdf",
        bytes: Uint8List(2),
        caption: "The lease",
        voiceMs: null,
        voiceBars: null,
      ),
    ]);
    await saved();
    await (await start()).recoverUnsent(route);
    check(await files()).deepEquals([("a.pdf", "Two\nThe lease")]);
  });

  test("a file is back once, whatever still held it", () async {
    DraftItem item(String id, String caption) => (
      id: id,
      name: "$id.pdf",
      mime: "application/pdf",
      bytes: Uint8List(2),
      caption: caption,
      voiceMs: null,
      voiceBars: null,
    );
    final OpenBubblesNetwork before = await start();
    silent = true;
    // The first reaches the worker, and the second waits for it.
    for (final id in ["a", "b"]) {
      unawaited(
        before.sendMedia(
          route,
          Uint8List(2),
          name: "$id.pdf",
          mime: "application/pdf",
          fileId: id,
        ),
      );
    }
    // The app is closed before the draft lets go of either.
    await MediaDrafts.save(local, room, [
      item("a", ""),
      item("b", "The lease"),
      item("c", "The keys"),
    ]);
    await saved();
    await (await start()).recoverUnsent(route);
    check(await files())
        .deepEquals([("b.pdf", "The lease"), ("c.pdf", "The keys")]);
  });

  test("a file the worker had does not come back for waiting again", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    // Sent again while the first try is still unanswered.
    for (final caption in ["The lease", "The lease"]) {
      unawaited(
        before.sendMedia(
          route,
          Uint8List(2),
          name: "a.pdf",
          mime: "application/pdf",
          caption: caption,
          fileId: "a",
        ),
      );
    }
    unawaited(before.send(route, "The keys"));
    await saved();
    check(asked).deepEquals(["a.pdf"]);
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await files()).isEmpty();
    check((await text()).$1).equals("The keys");
    // It shows once, as unconfirmed, and one copy is kept of it.
    check(after.chats[route]!.values.where((m) => m["status"] == "uncertain"))
        .length
        .equals(1);
    final OpenBubblesNetwork third = await start();
    await third.recoverUnsent(route);
    check(await files()).isEmpty();
  });

  test("words written for a second try are not lost with it", () async {
    Future<void> send(OpenBubblesNetwork network, String id, String caption) =>
        network.sendMedia(
          route,
          Uint8List(2),
          name: "$id.pdf",
          mime: "application/pdf",
          caption: caption,
          fileId: id,
        );
    final OpenBubblesNetwork before = await start();
    silent = true;
    // The first try is still unanswered.
    for (final caption in ["The lease", "The new lease", "The new lease"]) {
      unawaited(send(before, "a", caption));
    }
    await saved();
    check(asked).deepEquals(["a.pdf"]);
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    // The file shows as unconfirmed, and is not there to be sent twice.
    check(await files()).isEmpty();
    check((await text()).$1).equals("The new lease");
  });

  test("words written for a file still in the draft join it", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    unawaited(before.send(route, "One"));
    unawaited(
      before.sendMedia(
        route,
        Uint8List(2),
        name: "a.pdf",
        mime: "application/pdf",
        caption: "The new lease",
        fileId: "a",
      ),
    );
    await MediaDrafts.save(local, room, [
      (
        id: "a",
        name: "a.pdf",
        mime: "application/pdf",
        bytes: Uint8List(2),
        caption: "The lease",
        voiceMs: null,
        voiceBars: null,
      ),
    ]);
    await saved();
    await (await start()).recoverUnsent(route);
    check(await files()).deepEquals([("a.pdf", "The new lease\nThe lease")]);
  });

  test(
    "words for a second try are not lost with the draft that held them",
    () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      for (final caption in ["The lease", "The new lease"]) {
        unawaited(
          before.sendMedia(
            route,
            Uint8List(2),
            name: "a.pdf",
            mime: "application/pdf",
            caption: caption,
            fileId: "a",
          ),
        );
      }
      // The app is closed before the draft lets go of the second try.
      await MediaDrafts.save(local, room, [lease("The new lease")]);
      await saved();
      await (await start()).recoverUnsent(route);
      check(await files()).isEmpty();
      check((await text()).$1).equals("The new lease");
    },
  );

  for (final handed in [false, true]) {
    test(
      "captions joined on a start that was cut off are not joined again, "
      "${handed ? "after the first try went out" : "with none out"}",
      () async {
        final OpenBubblesNetwork before = await start();
        silent = true;
        // What went first was handed over, and the rest waits for it.
        if (!handed) unawaited(before.send(route, "One"));
        for (final caption in [if (handed) "The lease", "The new lease"]) {
          unawaited(
            before.sendMedia(
              route,
              Uint8List(2),
              name: "a.pdf",
              mime: "application/pdf",
              caption: caption,
              fileId: "a",
            ),
          );
        }
        await saveAppleDraft(room, "Typed since", null);
        await saved();
        final Map<String, Uint8List> copied = {
          for (final key in copies()) key: storage[key]!,
        };
        await (await start()).recoverUnsent(route);
        final List<(String, String)> once = await files();
        final (String, String?) words = await text();
        check([for (final (_, caption) in once) caption, words.$1])
            .any((it) => it.equals("The new lease\nTyped since"));
        await saved();

        // The draft was saved, and the app closed before the copies went.
        storage.addAll(copied);
        await (await start()).recoverUnsent(route);
        check(await files()).deepEquals(once);
        check(await text()).equals(words);
      },
    );
  }

  test("a voice note comes back as one", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    unawaited(before.send(route, "One"));
    unawaited(
      before.sendMedia(
        route,
        Uint8List(4),
        name: "note.m4a",
        mime: "audio/mp4",
        voice: true,
        voiceMs: 4000,
        voiceBars: [0, 1],
      ),
    );
    await saved();
    await (await start()).recoverUnsent(route);
    final StagedMedia staged = await StagedDrafts.load(local, room);
    final DraftVoice voice = staged.voices[staged.items.single.id]!;
    check(voice.ms).equals(4000);
    check(voice.bars).isNotNull().deepEquals([0, 1]);
  });

  test(
    "what the worker had is shown as unconfirmed, never as a draft",
    () async {
      final OpenBubblesNetwork before = await start();
      silent = true;
      unawaited(before.send(route, "One"));
      await saved();
      final String id = before.chats[route]!.keys.last;

      OpenBubblesNetwork after = await start();
      await after.recoverUnsent(route);
      check(await text()).equals(("", null));
      Wire row = after.chats[route]![id]!;
      check(row["text"]).equals("One");
      check(row["status"]).equals("uncertain");
      check(canRespond(row)).isFalse();
      // It stays through what the worker says about other messages.
      await after.request("poll");
      check(after.chats[route]!.keys).deepEquals(["theirs", id]);

      // The worker did send it: its own row takes over, for good.
      rows.add({...row, "status": "submitted", "text": "One", "time": 5});
      await after.request("poll");
      check(after.chats[route]!.keys).deepEquals(["theirs", id]);
      row = after.chats[route]![id]!;
      check(row["status"]).equals("submitted");
      await saved();
      check(copies()).isEmpty();
      after = await start();
      await after.recoverUnsent(route);
      check(after.chats[route]![id]!["status"]).equals("submitted");
      check(asked).deepEquals(["One"]);
    },
  );

  test("clearing the history clears what is unconfirmed", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    unawaited(before.send(route, "One"));
    await saved();
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(after.chats[route]!.values.map((row) => row["status"]))
        .deepEquals(["received", "uncertain"]);
    await after.request("clearHistory");
    check(after.chats).isEmpty();
    await after.request("poll");
    check(after.chats).isEmpty();
    await saved();
    check(copies()).isEmpty();
    final OpenBubblesNetwork third = await start();
    await third.recoverUnsent(route);
    check(third.chats).isEmpty();
  });

  test("clearing the history reaches chats that were not opened", () async {
    final OpenBubblesNetwork before = await start();
    silent = true;
    // The first message to someone new: the worker keeps no row of it.
    unawaited(before.send(other, "One"));
    await saved();
    final OpenBubblesNetwork after = await start();
    await after.request("clearHistory");
    await saved();
    check(copies()).isEmpty();
    check(after.chats).isEmpty();
    final OpenBubblesNetwork third = await start();
    await third.recoverUnsent(other);
    check(third.chats).isEmpty();
  });

  test("a first message to someone new is listed again", () async {
    OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(network.send(other, "Hello"));
    await saved();
    final int now = DateTime.now().millisecondsSinceEpoch;

    // Nobody opens the chat: it is there with its draft, until that is gone.
    for (var run = 0; run < 2; run++) {
      network = await start();
      await saved();
      check(network.chats[other]).isNotNull().isEmpty();
      check(network.waitingSince(other)).isNotNull().isCloseTo(now, 60000);
      check(await text(other)).equals(("Hello", null));
      // Looking at it and leaving again doesn't unlist it.
      network.releaseDirect(other, scope);
      await network.request("poll");
      check(network.chats).containsKey(other);
    }
    await saveAppleDraft(localRoomId(other, scope), "", null);
    network = await start();
    await saved();
    check(network.chats.keys).deepEquals([route]);
    check(asked).deepEquals(["One"]);
  });

  test("a first message that is refused stays listed with its draft", () async {
    final String elsewhere = localRoomId(other, scope);
    OpenBubblesNetwork network = await start();
    // The second time, the chat is one an earlier run left.
    for (var run = 0; run < 2; run++) {
      code = "offline";
      check(await network.send(other, "Hello")).isFalse();
      // The chat hands it back to its draft, on that answer.
      await saveAppleDraft(elsewhere, "Hello", null);
      network.handedBack(elsewhere, "Hello");
      await saved();
      network.releaseDirect(other, scope);
      check(network.chats[other]).isNotNull().isEmpty();
      check(copies().where((key) => key.contains(elsewhere))).isEmpty();

      code = null;
      network = await start();
      await saved();
      check(network.chats[other]).isNotNull().isEmpty();
      check(await text(other)).equals(("Hello", null));
    }
    // Once it is sent the worker has the chat, so nothing is left behind.
    await saveAppleDraft(elsewhere, "", null);
    check(await network.send(other, "Hello")).isTrue();
    await saved();
    check(storage).isEmpty();
  });

  test("a first message the worker had is listed as unconfirmed", () async {
    OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(other, "Hello"));
    await saved();
    network = await start();
    await saved();
    check(network.chats[other]).isNotNull();
    check(network.chats[other]!.values.single["status"]).equals("uncertain");
    // Another login sees nothing of it.
    scope = "b" * 32;
    network = await start();
    await saved();
    check(network.chats.keys).deepEquals([route]);
  });

  test("a sent message leaves no copy behind", () async {
    final OpenBubblesNetwork network = await start();
    check(await network.send(route, "One")).isTrue();
    check(await photo(network, "garden.jpg")).isTrue();
    await saved();
    check(storage).isEmpty();
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await text()).equals(("", null));
    check(await files()).isEmpty();
    check(asked).deepEquals(["One", "garden.jpg"]);
  });

  test("a refused message leaves no copy once it is handed back", () async {
    final OpenBubblesNetwork network = await start();
    code = "offline";
    check(await network.send(route, "One")).isFalse();
    await saved();
    check(copies()).isNotEmpty();
    network.handedBack(room, "One");
    await saved();
    check(storage).isEmpty();
  });

  test("a refused message that is not handed back returns later", () async {
    final OpenBubblesNetwork network = await start();
    code = "offline";
    check(await network.send(route, "One")).isFalse();
    // It may have been sent all the same, so it is not a draft again.
    code = "send_uncertain";
    check(await network.send(route, "Two")).isFalse();
    await saved();
    code = null;
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await text()).equals(("One", null));
    check(after.chats[route]!.values.last["text"]).equals("Two");
    check(after.chats[route]!.values.last["status"]).equals("uncertain");
    check(asked).deepEquals(["One", "Two"]);
  });

  test("opening the chat again takes nothing from what still waits", () async {
    final OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(network.send(route, "Two"));
    await network.recoverUnsent(route);
    check(await text()).equals(("", null));
    check(network.chats[route]!.values.map((r) => r["status"]))
        .deepEquals(["received", "sending", "sending"]);
  });

  test("a message that can't be saved is still sent", () async {
    full = (key) => key.contains(":unsent");
    final OpenBubblesNetwork network = await start();
    check(await network.send(route, "One")).isTrue();
    check(await photo(network, "garden.jpg")).isTrue();
    check(asked).deepEquals(["One", "garden.jpg"]);
  });

  test("a message that can't be marked as sent keeps no copy", () async {
    final OpenBubblesNetwork network = await start();
    silent = true;
    polling = Completer();
    final Future<bool> poll = network.request("poll");
    unawaited(network.send(route, "One"));
    await saved();
    String copy() => latin1.decode(
      storage[copies().singleWhere((key) => key.contains(room))]!,
    );
    check(copy()).contains("One");
    check(copy()).not((it) => it.contains("handed"));
    // Its copy says it still waits, and the phone runs out of room.
    full = (key) => key.contains(":unsent");
    polling!.complete();
    await poll;
    await saved();
    check(asked).deepEquals(["One"]);
    check(copies().where((key) => key.contains(room))).isEmpty();
    full = (_) => false;
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await text()).equals(("", null));
  });

  test("a file too large to save is sent, and keeps its words", () async {
    // Only the file itself, which is saved apart from the list, is refused.
    full = (key) =>
        key.contains(":unsent") &&
        jsonDecode(key) is List &&
        ((jsonDecode(key) as List<Object?>).last! as String) != room;
    OpenBubblesNetwork network = await start();
    check(await photo(network, "garden.jpg")).isTrue();
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(photo(network, "pond.jpg", caption: "The pond"));
    await saved();
    network = await start();
    await network.recoverUnsent(route);
    check(await files()).isEmpty();
    check(await text()).equals(("The pond", null));
  });

  test("more than one draft can hold waits for the next start", () async {
    const int size = 12 * 1024 * 1024;
    final OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    for (final name in ["a.jpg", "b.jpg", "c.jpg"]) {
      unawaited(photo(network, name, caption: name, size: size));
    }
    await saved();
    await (await start()).recoverUnsent(route);
    check(await files()).deepEquals([("a.jpg", "a.jpg"), ("b.jpg", "b.jpg")]);
    // Those were sent since.
    await MediaDrafts.save(local, room, []);
    await (await start()).recoverUnsent(route);
    check(await files()).deepEquals([("c.jpg", "c.jpg")]);
  });

  test("closed again halfway through, nothing is lost", () async {
    final OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(network.send(route, "Two"));
    await saved();
    // The draft is written, but the list it came from can't be.
    full = (key) => key.contains(":unsent");
    await (await start()).recoverUnsent(route);
    check(await text()).equals(("Two", null));
    full = (_) => false;
    await (await start()).recoverUnsent(route);
    check((await text()).$1).contains("Two");
    check(asked).deepEquals(["One"]);
  });

  test("an unreadable list is kept apart, and sending goes on", () async {
    OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    await saved();
    final String key = copies().singleWhere((k) => k.contains(room));
    storage[key] = Uint8List.fromList([0]);
    silent = false;
    network = await start();
    await network.recoverUnsent(route);
    await saved();
    // Nothing is new yet, so it stays.
    check(storage[key]).isNotNull().deepEquals([0]);
    check(await network.send(route, "Two")).isTrue();
    await saved();
    check(aside[key]).isNotNull().deepEquals([0]);
    // What is sent from here on is safe again.
    silent = true;
    unawaited(network.send(route, "Three"));
    unawaited(network.send(route, "Four"));
    await saved();
    network = await start();
    await network.recoverUnsent(route);
    check(await text()).equals(("Four", null));
  });

  test("a list the phone can't read for a moment is kept", () async {
    OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(network.send(route, "Two"));
    unawaited(network.send(other, "Hello"));
    await saved();
    broken = (key) => key.contains(":unsent");
    network = await start();
    await network.recoverUnsent(route);
    unawaited(network.send(route, "Three"));
    unawaited(network.send(route, "Four"));
    await Future<void>.delayed(const Duration(milliseconds: 500));
    await saved();
    check(aside).isEmpty();
    broken = (_) => false;
    unawaited(network.send(route, "Five"));
    await saved();
    network = await start();
    await network.recoverUnsent(route);
    check(await text()).equals(("Two\nFour\nFive", null));
    await network.recoverUnsent(other);
    check(await text(other)).equals(("Hello", null));
    check(aside).isEmpty();
  });

  test("an unreadable list of chats makes way for a new one", () async {
    OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    await saved();
    final String key = copies().singleWhere((k) => k.contains(":rooms"));
    storage[key] = Uint8List.fromList([0]);
    network = await start();
    await saved();
    check(storage[key]).isNotNull().deepEquals([0]);
    unawaited(network.send(other, "Hello"));
    unawaited(network.send(other, "Again"));
    await saved();
    check(aside[key]).isNotNull().deepEquals([0]);
    network = await start();
    await saved();
    check(network.chats[other]).isNotNull();
    check(await text(other)).equals(("Again", null));
  });

  test("a draft that can never be read holds nothing back", () async {
    OpenBubblesNetwork network = await start();
    await saveAppleDraft(room, "Old", null);
    silent = true;
    unawaited(network.send(route, "One"));
    unawaited(network.send(route, "Two"));
    unawaited(network.send(other, "Hello"));
    await saved();
    final String key = storage.keys.singleWhere(
      (k) => k.contains(appleTextDrafts),
    );
    storage[key] = Uint8List.fromList([0]);
    network = await start();
    await network.recoverUnsent(route);
    check(await text()).equals(("Two", null));
    check(aside.keys).deepEquals([key]);
    // It goes with the rest of the login.
    await network.signOut();
    check(aside).isEmpty();
  });

  test("signing out of iMessage leaves nothing saved", () async {
    final OpenBubblesNetwork network = await start();
    silent = true;
    unawaited(network.send(route, "One"));
    final Future<bool> second = network.send(route, "Two");
    unawaited(photo(network, "garden.jpg"));
    await saved();
    check(copies()).isNotEmpty();
    await network.signOut();
    await saved();
    check(storage).isEmpty();
    // The chat that was open hands back what it had, too late to be kept.
    await saveAppleDraft(room, "Two", null);
    await saved();
    check(storage).isEmpty();
    second.ignore();
    final OpenBubblesNetwork after = await start();
    await after.recoverUnsent(route);
    check(await text()).equals(("", null));
    check(after.chats[route]!.keys).deepEquals(["theirs"]);
  });
}
