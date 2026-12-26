import "dart:async";
import "dart:math" as math;

import "package:checks/checks.dart";
import "package:flutter/gestures.dart" show kSecondaryMouseButton;
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/app/app.dart";
import "package:loom_ui_shell/src/features/ghost/ghost_store.dart";
import "package:loom_ui_shell/src/features/inbox/application/inbox_rows.dart";
import "package:loom_ui_shell/src/features/inbox/application/room_reads.dart";
import "package:loom_ui_shell/src/features/inbox/data/room_list.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

/// Keeps which rooms were marked read.
class _Reads extends MockLoom {
  final read = <String>[];

  @override
  Future<void> markRead({
    required String roomId,
    bool private = false,
    String? upTo,
  }) {
    read.add(roomId);
    return super.markRead(roomId: roomId, private: private, upTo: upTo);
  }
}

/// Twelve unread rooms, on a server that answers a read when told to.
class _Busy extends MockLoom {
  final updates = StreamController<List<RoomSummary>>();
  final status = StreamController<String>.broadcast();
  final sent = <String, String?>{};
  Completer<void>? naming;
  final waiting = <(String, Completer<void>)>[];
  String newest = "first";
  int most = 0;

  @override
  String? get addressBook => null;
  @override
  Stream<List<RoomSummary>> rooms() => updates.stream;
  @override
  Stream<String> startSync() async* {
    yield "synced";
    yield* status.stream;
  }

  @override
  Future<String?> newestEvent({required String roomId}) async {
    await naming?.future;
    return newest;
  }

  @override
  Future<void> markRead({
    required String roomId,
    bool private = false,
    String? upTo,
  }) {
    sent[roomId] = upTo;
    final answer = Completer<void>();
    waiting.add((roomId, answer));
    most = math.max(most, waiting.length);
    return answer.future;
  }
}

RoomSummary _room(String id, {int ts = 1}) => RoomSummary(
  id: id,
  name: id,
  lastSender: "@mira:loom.test",
  lastMessage: "hello",
  lastTs: BigInt.from(ts),
  unread: BigInt.one,
  faces: const [],
  reactions: true,
  previewSettled: true,
  lastRead: false,
  encrypted: true,
  network: "matrix",
  dmIdentifiers: const [],
  isDirect: false,
  markedUnread: false,
  invite: false,
  isSpace: false,
  isChannel: false,
  isBridgeBot: false,
  favourite: false,
  lowPriority: false,
  muted: false,
  archived: false,
);

void main() {
  group("the menu of a server", _menu);
  group("many reads", _many);
}

/// The offline preview's Channels: Field Notes has Studio radio and Darkroom
/// (both unread) and Gear swap; Cutting Room has Edit suite.
void _menu() {
  late _Reads session;
  String room(String id) =>
      session.book.contacts.firstWhere((p) => p.id == id).routes.first.roomId;
  Finder key(String name) => find.byKey(ValueKey(name));

  Future<void> channels(WidgetTester t) async {
    SharedPreferences.setMockInitialValues({});
    session = _Reads();
    t.view.physicalSize = const Size(420, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session)],
        child: const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byTooltip("Channels"));
    await t.pumpAndSettle();
    await session.markUnread(roomId: room("edits"));
    await t.pumpAndSettle();
    for (final id in ["studio", "darkroom", "edits"]) {
      check(key("active $id"), because: id).findsOne();
    }
  }

  final Finder item = find.widgetWithText(MenuItemButton, "Mark all as read");

  testWidgets("a hold on a server marks its channels read, and no others", (
    t,
  ) async {
    await channels(t);
    await t.longPress(key("strip Field Notes"));
    await t.pumpAndSettle();
    check(session.read, because: "the hold alone reads nothing").isEmpty();
    await t.tap(item);
    await t.pumpAndSettle();
    check(session.read).unorderedEquals([room("studio"), room("darkroom")]);
    check(key("active studio")).findsNothing();
    check(key("active darkroom")).findsNothing();
    check(key("active edits")).findsOne();
    // It is no way of picking the server.
    check(find.text("Servers & communities")).findsOne();
  });

  testWidgets("a hold on All marks every channel read, muted ones too, and no "
      "chat", (t) async {
    await channels(t);
    await session.setMuted(roomId: room("darkroom"), on: true);
    await t.pumpAndSettle();
    await t.longPress(key("strip"));
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
    for (final id in ["studio", "darkroom", "edits"]) {
      check(session.read, because: id).contains(room(id));
    }
    check(find.text("Active now")).findsNothing();
    final Set<String> chats = {
      for (final p in session.book.contacts)
        if (p.kind == Kind.chats)
          for (final e in p.routes) e.roomId,
    };
    check(session.read.toSet().intersection(chats)).isEmpty();
  });

  testWidgets("a hold on a server's card and a right-click open it too", (
    t,
  ) async {
    await channels(t);
    await t.longPress(
      find.descendant(
        of: key("server Cutting Room"),
        matching: find.text("Cutting Room"),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
    check(session.read).deepEquals([room("edits")]);

    await t.tap(key("strip Field Notes"), buttons: kSecondaryMouseButton);
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
    check(session.read).length.equals(3);
    // With nothing left to read there is no menu, nor with Ghost Mode on.
    await session.markUnread(roomId: room("edits"));
    final ProviderContainer container = ProviderScope.containerOf(
      t.element(key("strip")),
    );
    await container.read(ghostProvider(session)).setGlobal(ghostForever);
    await t.pumpAndSettle();
    await t.longPress(key("strip"));
    await t.pumpAndSettle();
    check(item).findsNothing();
    check(find.text("All"), because: "its name, in full").findsExactly(2);
    await container.read(ghostProvider(session)).setGlobal(null);
    await t.pumpAndSettle();
    await t.longPress(key("strip"));
    await t.pumpAndSettle();
    await t.tap(item);
    await t.pumpAndSettle();
    await t.longPress(key("strip"));
    await t.pumpAndSettle();
    check(item).findsNothing();
  });
}

void _many() {
  final List<String> ids = [for (var i = 0; i < 12; i++) "!room$i:loom.test"];
  late _Busy session;
  late ProviderContainer container;

  int unread() => container
      .read(inboxRowsProvider(session))
      .requireValue
      .fold(0, (sum, r) => sum + r.unread);
  Future<void> turn() => Future<void>.delayed(const Duration(milliseconds: 5));
  Future<Set<String>> all() =>
      container.read(roomReadsProvider(session).notifier).markAll(ids);
  Future<void> answer({Set<String> refuse = const {}}) async {
    while (session.waiting.isNotEmpty) {
      final (String id, Completer<void> to) = session.waiting.removeAt(0);
      refuse.contains(id)
          ? to.completeError(Exception("forbidden"))
          : to.complete();
      await turn();
    }
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    session = _Busy()..updates.add([for (final id in ids) _room(id)]);
    addTearDown(session.updates.close);
    container = ProviderContainer.test(overrides: previewOverrides(session))
      ..listen(inboxRowsProvider(session), (_, _) {});
    await container.read(roomListProvider(session).future);
    await turn();
    check(unread()).equals(12);
  });

  test("lose their badges at once, and go out a few at a time", () async {
    final Future<Set<String>> done = all();
    check(unread()).equals(0);
    await turn();
    check(session.sent).length.equals(4);
    // What comes in while they wait is not read by them.
    session.newest = "later";
    await answer();
    check(await done).isEmpty();
    check(session.sent.keys).unorderedEquals(ids);
    check(session.sent.values.toSet()).deepEquals({"first"});
    check(session.most).equals(4);
    check(unread()).equals(0);
  });

  test("a refused one gets its badge back, and the others go on", () async {
    final Future<Set<String>> done = all();
    await turn();
    await answer(refuse: {ids[1], ids[11]});
    check(await done).unorderedEquals([ids[1], ids[11]]);
    check(session.sent).length.equals(12);
    check(unread()).equals(2);
  });

  test("Ghost Mode turned on meanwhile stops those not yet sent", () async {
    final Future<Set<String>> done = all();
    await turn();
    await container.read(ghostProvider(session)).setGlobal(ghostForever);
    await answer();
    await done;
    check(session.sent).length.equals(4);
    await container.read(ghostProvider(session)).setGlobal(null);
    await turn();
    check(unread()).equals(8);
  });

  test("one with a new message before its turn stays unread", () async {
    session.naming = Completer<void>();
    final Future<Set<String>> done = all();
    await turn();
    // The last room's turn to be named has yet to come.
    session.updates.add([
      for (final id in ids) _room(id, ts: id == ids.last ? 2 : 1),
    ]);
    await turn();
    check(unread()).equals(1);
    session.naming!.complete();
    await turn();
    await answer();
    await done;
    check(session.sent.keys).unorderedEquals(ids.take(11));
    check(unread()).equals(1);
  });

  test("made offline go out a few at a time too", () async {
    session.status.add("error: offline");
    await turn();
    check(await all()).isEmpty();
    check(unread()).equals(0);
    check(session.sent).isEmpty();
    session.status.add("synced");
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    check(session.sent).length.equals(4);
    await answer();
    check(session.sent.keys).unorderedEquals(ids);
    check(session.most).equals(4);
    check(unread()).equals(0);
  });
}
