import "dart:async";
import "dart:convert";
import "dart:io";

import "package:checks/checks.dart";
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/components/touch_hold.dart";
import "package:loom_ui_shell/src/features/people/application/address_book.dart";
import "package:loom_ui_shell/src/features/people/application/people.dart";
import "package:loom_ui_shell/src/features/people/presentation/contact_edit_page.dart";
import "package:loom_ui_shell/src/features/people/presentation/contact_profile.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:material_ui/material_ui.dart";

const _theo = "!theo-matrix:example.org";
const _walks = "!weekenders-matrix:example.org";

/// The preview account, whose server can refuse what the page asks of it.
class _Account extends MockLoom {
  bool refuse = false;

  /// Holds the server's answer back until it completes.
  Completer<void>? answer;

  /// The chats as they come, and again whenever [known] changes.
  @override
  Stream<List<RoomSummary>> rooms() => Stream.multi((sink) {
    List<RoomSummary>? last;
    void add() {
      if (last case final rows?) sink.add(_named(rows));
    }

    known.addListener(add);
    final StreamSubscription<List<RoomSummary>> sub = super.rooms().listen((
      rows,
    ) {
      last = rows;
      add();
    });
    sink.onCancel = () {
      known.removeListener(add);
      return sub.cancel();
    };
  });

  /// Whether Theo's chat says whose Matrix account he is, so he can be
  /// ignored.
  final ValueNotifier<bool> known = ValueNotifier(true);

  List<RoomSummary> _named(List<RoomSummary> rows) => [
    for (final r in rows)
      if (r.id != _theo)
        r
      else
        RoomSummary(
          id: r.id,
          name: r.name,
          lastMessage: r.lastMessage,
          lastTs: r.lastTs,
          previewSettled: r.previewSettled,
          lastRead: r.lastRead,
          unread: r.unread,
          encrypted: r.encrypted,
          network: "matrix",
          dmIdentifiers: r.dmIdentifiers,
          dmUser: known.value ? "@theo:example.org" : null,
          isDirect: true,
          markedUnread: r.markedUnread,
          invite: false,
          isSpace: false,
          isChannel: false,
          isBridgeBot: false,
          favourite: r.favourite,
          lowPriority: r.lowPriority,
          muted: r.muted,
          archived: r.archived,
          faces: r.faces,
          reactions: r.reactions,
        ),
  ];

  @override
  Future<RoomDetails> roomDetails({required String roomId}) async {
    final RoomDetails own = await super.roomDetails(roomId: roomId);
    return RoomDetails(
      topic: own.topic,
      canSetTopic: false,
      canEncrypt: false,
      canRename: false,
      canSetAvatar: true,
      canInvite: false,
    );
  }

  @override
  Future<void> setIgnored({required String userId, required bool on}) async {
    await answer?.future;
    if (refuse) throw StateError("refused");
    await super.setIgnored(userId: userId, on: on);
  }

  @override
  Future<void> leaveRoom({required String roomId}) async {
    if (refuse) throw StateError("refused");
    await super.leaveRoom(roomId: roomId);
  }

  @override
  Future<void> setRoomAvatar({
    required String roomId,
    required List<int> bytes,
  }) async => throw StateError("refused");
}

/// Opens the page of [room]'s chat from a page with one button.
Future<AddressBook> _open(
  WidgetTester t,
  _Account session,
  String room, {
  Size size = const Size(420, 860),
  bool still = false,
  bool announces = true,
}) async {
  t.view.devicePixelRatio = 1;
  t.view.physicalSize = size;
  addTearDown(t.view.reset);
  final container = ProviderContainer.test(
    overrides: previewOverrides(session),
  );
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: (c, child) => MediaQuery(
          data: MediaQuery.of(c)
              .copyWith(disableAnimations: still, supportsAnnounce: announces),
          child: child!,
        ),
        home: Scaffold(
          body: Consumer(
            builder: (c, ref, _) {
              final Contact? card = ref
                  .watch(contactsProvider(session))
                  .value
                  ?.where((p) => p.routes.any((r) => r.roomId == room))
                  .firstOrNull;
              return TextButton(
                onPressed: card == null
                    ? null
                    : () => unawaited(openContactProfile(c, card)),
                child: const Text("Open"),
              );
            },
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  await t.tap(find.text("Open"));
  await t.pumpAndSettle();
  final AddressBook book = container.read(addressBookProvider(session));
  return book;
}

Future<void> _pick(WidgetTester t, String action) async {
  await t.tap(find.byTooltip("More options"));
  await t.pumpAndSettle();
  await t.tap(find.text(action));
}

/// Every text on screen that does not scroll with a page or a menu: one that
/// is drawn over the page.
List<String?> _floating() => [
  for (final Element e in find.byType(Text).evaluate())
    if (Scrollable.maybeOf(e) == null) (e.widget as Text).data,
];

/// Runs through what is on screen for the next [time].
Future<void> _watch(WidgetTester t, Duration time) async {
  for (
    Duration at = Duration.zero;
    at < time;
    at += const Duration(milliseconds: 50)
  ) {
    await t.pump(const Duration(milliseconds: 50));
    check(because: "nothing floats over the page", _floating()).isEmpty();
  }
}

/// Whether a screen reader is told of [text] as it appears.
bool _announced(WidgetTester t, String text) =>
    t.getSemantics(find.text(text)).flagsCollection.isLiveRegion;

void main() {
  testWidgets("copying from a network chip's menu says so on that chip", (
    t,
  ) async {
    final SemanticsHandle reader = t.ensureSemantics();
    await _open(t, _Account(), _theo);
    // The card's own label may say Matrix too.
    final Finder chip = find.descendant(
      of: find.byType(TouchHold),
      matching: find.text("Matrix"),
    );
    check(chip).findsOne();
    await t.longPress(chip);
    await t.pumpAndSettle();
    await t.tap(find.textContaining("Copy "));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    check(find.text("Copied")).findsOne();
    check(chip).findsNothing();
    check(_announced(t, "Copied")).isTrue();
    await _watch(t, const Duration(seconds: 2));
    // Then the chip is the network's again.
    check(find.text("Copied")).findsNothing();
    check(chip).findsOne();
    reader.dispose();
  });

  testWidgets("sharing a contact says Copied on the menu row, then closes it", (
    t,
  ) async {
    String? clipboard;
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == "Clipboard.setData") {
          clipboard = (call.arguments as Map)["text"] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final SemanticsHandle reader = t.ensureSemantics();
    await _open(t, _Account(), _theo);
    await _pick(t, "Share contact");
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    check(clipboard).isNotNull().contains("Theo Ellis");
    check(find.text("Copied")).findsOne();
    check(_announced(t, "Copied")).isTrue();
    // The rest of the menu has not moved from under it.
    check(find.text("Edit details")).findsOne();
    await _watch(t, const Duration(seconds: 2));
    check(find.text("Edit details")).findsNothing();
    check(find.text("Copied")).findsNothing();
    check(find.text("Networks")).findsOne();

    // Closed by hand first, it does not take the page with it.
    await _pick(t, "Share contact");
    await t.pump(const Duration(milliseconds: 100));
    await t.tapAt(const Offset(4, 600));
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    check(find.text("Networks")).findsOne();
    reader.dispose();
  });

  testWidgets("saving and removing a contact stay said in the page", (t) async {
    final AddressBook book = await _open(t, _Account(), _theo);
    final String id = book.cards
        .firstWhere((c) => c.routes.any((r) => r.roomId == _theo))
        .id;
    if (!book.store.saved(id)) {
      await _pick(t, "Save to Loom");
      await t.pump();
      await _watch(t, const Duration(seconds: 10));
      check(find.text("Saved to Loom")).findsOne();
      check(book.store.saved(id)).isTrue();
    }

    // No and a tap beside the question both change nothing.
    for (final Future<void> Function() no in [
      () => t.tap(find.text("Cancel")),
      () => t.tapAt(const Offset(4, 4)),
      () => t.binding.handlePopRoute(),
    ]) {
      await _pick(t, "Remove from Loom");
      await t.pumpAndSettle();
      check(find.text("Remove from Loom?")).findsOne();
      check(
        find.text(
          "Removes Theo Ellis from your Loom Contacts without deleting your phone contacts or chats.",
        ),
      ).findsOne();
      await no();
      await t.pumpAndSettle();
      check(book.store.saved(id)).isTrue();
      check(find.text("Removed from Loom")).findsNothing();
    }

    await _pick(t, "Remove from Loom");
    await t.pumpAndSettle();
    await t.tap(find.text("Remove"));
    await t.pumpAndSettle();
    await _watch(t, const Duration(seconds: 10));
    check(book.store.saved(id)).isFalse();
    check(find.text("Removed from Loom")).findsOne();
    check(find.text("Saved to Loom")).findsNothing();
    // Nothing went wrong, so there is nothing to try again.
    check(find.text("Try again")).findsNothing();
    await t.tap(find.byTooltip("Dismiss"));
    await t.pumpAndSettle();
    check(find.text("Removed from Loom")).findsNothing();
  });

  testWidgets("the editor asks the same before removing, and the page says "
      "it is done", (t) async {
    final AddressBook book = await _open(t, _Account(), _theo);
    final String id = book.cards
        .firstWhere((c) => c.routes.any((r) => r.roomId == _theo))
        .id;
    book.store.save(id);
    await book.commit();
    await t.pumpAndSettle();
    for (final (String answer, bool saved) in [
      ("Cancel", true),
      ("Remove", false),
    ]) {
      if (find.byType(ContactEditPage).evaluate().isEmpty) {
        await _pick(t, "Edit details");
        await t.pumpAndSettle();
      }
      final Finder remove = find.text("Remove from Loom");
      await t.scrollUntilVisible(
        remove,
        120,
        scrollable: find
            .descendant(
              of: find.byType(ContactEditPage),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await t.tap(remove);
      await t.pumpAndSettle();
      check(find.text("Remove from Loom?")).findsOne();
      await t.tap(
        find.descendant(of: find.byType(Dialog), matching: find.text(answer)),
      );
      await t.pumpAndSettle();
      check(book.store.saved(id)).equals(saved);
      check(find.byType(ContactEditPage).evaluate().isNotEmpty).equals(saved);
    }
    check(find.text("Removed from Loom")).findsOne();
  });

  testWidgets("a refusal to ignore, or to stop, stays in the page until it is "
      "dismissed or tried again", (t) async {
    final SemanticsHandle reader = t.ensureSemantics();
    final session = _Account()..refuse = true;
    // Short enough to scroll, so the notice may be off screen.
    await _open(t, session, _theo, size: const Size(420, 420));
    await t.drag(find.text("Networks"), const Offset(0, -200));
    await t.pumpAndSettle();
    await _pick(t, "Ignore on Matrix");
    await t.pumpAndSettle();
    await t.tap(find.text("Ignore"));
    await t.pumpAndSettle();
    await _watch(t, const Duration(seconds: 30));
    final Finder failed = find.text("Could not ignore Theo Ellis");
    check(failed.hitTestable()).findsOne();
    check(_announced(t, "Could not ignore Theo Ellis")).isTrue();
    await t.tap(find.byTooltip("Dismiss"));
    await t.pumpAndSettle();
    check(failed).findsNothing();

    // Tried again from the notice, and this time it works.
    await _pick(t, "Ignore on Matrix");
    await t.pumpAndSettle();
    await t.tap(find.text("Ignore"));
    await t.pumpAndSettle();
    session.refuse = false;
    await t.tap(find.text("Try again"));
    await t.pumpAndSettle();
    await t.tap(find.text("Ignore"));
    await t.pumpAndSettle();
    check(failed).findsNothing();

    session.refuse = true;
    await _pick(t, "Stop ignoring");
    await t.pumpAndSettle();
    await _watch(t, const Duration(seconds: 30));
    check(find.text("Theo Ellis is still ignored").hitTestable()).findsOne();
    reader.dispose();
  });

  testWidgets("a photo the room refuses is said in its page", (t) async {
    const channel = MethodChannel("plugins.flutter.io/image_picker");
    final Directory folder = Directory.systemTemp.createTempSync("loom-photo");
    addTearDown(() => folder.deleteSync(recursive: true));
    // Not a picture: the choice itself is what goes wrong.
    final file = File("${folder.path}/picked")
      ..writeAsBytesSync(utf8.encode("not a picture"));
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => file.path,
    );
    addTearDown(
      () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await _open(t, _Account(), _walks);
    final Finder wrong = find.text("Choose a JPEG or PNG image.");
    await t.runAsync(() async {
      await _pick(t, "Change chat photo");
      for (var i = 0; i < 100 && wrong.evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 50));
      }
    });
    await _watch(t, const Duration(seconds: 30));
    check(wrong).findsOne();
    check(find.text("Try again")).findsOne();

    // A picture the server then turns down.
    file.writeAsBytesSync(
      base64Decode(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwAD"
        "hgGAWjR9awAAAABJRU5ErkJggg==",
      ),
    );
    final Finder refused = find.text("Could not change the photo.");
    await t.runAsync(() async {
      await t.tap(find.text("Try again"));
      for (var i = 0; i < 100 && refused.evaluate().isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await t.pump(const Duration(milliseconds: 50));
        if (find.text("Use photo").hitTestable().evaluate().isNotEmpty) {
          await t.tap(find.text("Use photo"));
        }
      }
    });
    await t.pumpAndSettle();
    check(refused).findsOne();
    check(wrong).findsNothing();
  });

  testWidgets("a result opens and closes like a fold, and at once with "
      "reduced motion", (t) async {
    double height() => t.getTopLeft(find.text("Networks")).dy;
    Future<void> refused() async {
      await _pick(t, "Ignore on Matrix");
      await t.pumpAndSettle();
      await t.tap(find.text("Ignore"));
      // The question closes, then the server answers.
      await t.pump();
    }

    await _open(t, _Account()..refuse = true, _theo);
    final double before = height();
    await refused();
    final seen = <double>{};
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 8));
      seen.add(height());
    }
    final double after = height();
    check(after).isGreaterThan(before + 30);
    check(seen.where((y) => y > before && y < after).length).isGreaterThan(5);
    await t.pumpWidget(const SizedBox());

    await _open(t, _Account()..refuse = true, _theo, still: true);
    await refused();
    await t.pump();
    await t.pump();
    check(height()).equals(after);
    await t.tap(find.byTooltip("Dismiss"));
    await t.pump();
    await t.pump();
    check(height()).equals(before);
  });

  testWidgets("a result that no longer holds is not said any longer", (
    t,
  ) async {
    final session = _Account();
    final AddressBook book = await _open(t, session, _theo);
    final String id = book.cards
        .firstWhere((c) => c.routes.any((r) => r.roomId == _theo))
        .id;
    book.store.save(id);
    await book.commit();
    await t.pumpAndSettle();
    await _pick(t, "Remove from Loom");
    await t.pumpAndSettle();
    await t.tap(find.text("Remove"));
    await t.pumpAndSettle();
    check(find.text("Removed from Loom")).findsOne();
    // Looking at the editor changes nothing; saving there keeps them.
    for (final answer in ["Cancel", "Done"]) {
      await _pick(t, "Edit details");
      await t.pumpAndSettle();
      await t.tap(find.text(answer));
      await t.pumpAndSettle();
      check(find.byType(ContactEditPage)).findsNothing();
      check(
        because: answer,
        find.text("Removed from Loom").evaluate().length,
      ).equals(answer == "Cancel" ? 1 : 0);
    }
    check(book.store.saved(id)).isTrue();

    // A failure goes by the name of now, and goes once it is done elsewhere.
    session.refuse = true;
    await _pick(t, "Ignore on Matrix");
    await t.pumpAndSettle();
    await t.tap(find.text("Ignore"));
    await t.pumpAndSettle();
    check(find.text("Could not ignore Theo Ellis")).findsOne();
    book.store.put("name/$id", "Theo Garden");
    await book.commit();
    await t.pumpAndSettle();
    check(find.text("Could not ignore Theo Garden")).findsOne();
    session.refuse = false;
    await session.setIgnored(userId: "@theo:example.org", on: true);
    await t.pumpAndSettle();
    check(find.textContaining("Could not ignore")).findsNothing();
  });

  testWidgets("a result leaves the page where somebody has moved it, and is "
      "read out", (t) async {
    final session = _Account()..refuse = true;
    await _open(t, session, _theo, size: const Size(420, 420));
    final ScrollPosition page = Scrollable.of(t.element(find.text("Networks")))
        .position;
    final Finder failed = find.text("Could not ignore Theo Ellis");
    Future<void> ignore() async {
      session.answer = Completer();
      await _pick(t, "Ignore on Matrix");
      await t.pumpAndSettle();
      await t.tap(find.text("Ignore"));
      await t.pumpAndSettle();
      t.takeAnnouncements();
    }

    Future<void> refused() async {
      session.answer!.complete();
      await t.pump();
      await t.pump();
      check(t.takeAnnouncements().map((a) => a.message))
          .deepEquals(["Could not ignore Theo Ellis"]);
    }

    Future<void> dismiss() async {
      page.jumpTo(0);
      await t.pumpAndSettle();
      check(failed.hitTestable()).findsOne();
      await t.tap(find.byTooltip("Dismiss"));
      await t.pumpAndSettle();
    }

    // Scrolled away since.
    await ignore();
    await t.dragFrom(const Offset(210, 380), const Offset(0, -200));
    await t.pumpAndSettle();
    final double at = page.pixels;
    check(at).isGreaterThan(50);
    await refused();
    await t.pumpAndSettle();
    check(page.pixels).equals(at);
    await dismiss();

    // With a finger still moving the page.
    await ignore();
    final TestGesture finger = await t.startGesture(const Offset(210, 380));
    await finger.moveBy(const Offset(0, -60));
    await finger.moveBy(const Offset(0, -60));
    await t.pump();
    final double held = page.pixels;
    await refused();
    await t.pump(const Duration(milliseconds: 300));
    check(page.pixels).equals(held);
    await finger.up();
    await t.pumpAndSettle();
    await dismiss();

    // On another page by then.
    page.jumpTo(80);
    await t.pump();
    await ignore();
    await _pick(t, "Edit details");
    await t.pumpAndSettle();
    check(find.byType(ContactEditPage)).findsOne();
    await refused();
    await t.pumpAndSettle();
    await t.tap(find.text("Cancel"));
    await t.pumpAndSettle();
    check(page.pixels).equals(80);
    await dismiss();
  });

  testWidgets("a result stays while it can't be told whether it holds", (
    t,
  ) async {
    final session = _Account();
    await session.setIgnored(userId: "@theo:example.org", on: true);
    await _open(t, session, _theo);
    session.refuse = true;
    await _pick(t, "Stop ignoring");
    await t.pumpAndSettle();
    final Finder still = find.text("Theo Ellis is still ignored");
    check(still).findsOne();
    // His chat no longer says who he is, for a moment.
    session.known.value = false;
    await t.pumpAndSettle();
    check(still).findsOne();
    session.known.value = true;
    await t.pumpAndSettle();
    check(still).findsOne();
    // Once it is known that he is not, it goes.
    session.refuse = false;
    await session.setIgnored(userId: "@theo:example.org", on: false);
    await t.pumpAndSettle();
    check(still).findsNothing();
  });

  testWidgets("where nothing can be announced, a live region says it", (
    t,
  ) async {
    final SemanticsHandle reader = t.ensureSemantics();
    final session = _Account()..refuse = true;
    await _open(
      t,
      session,
      _theo,
      size: const Size(420, 420),
      announces: false,
    );
    SemanticsFinder heard() => find.semantics.byPredicate(
      (node) =>
          node.label == "Could not ignore Theo Ellis" &&
          node.flagsCollection.isLiveRegion &&
          !node.flagsCollection.isHidden,
    );
    // Scrolled away, and on another page by the time the server answers.
    for (final Future<void> Function() away in [
      () => t.dragFrom(const Offset(210, 380), const Offset(0, -200)),
      () => _pick(t, "Edit details"),
    ]) {
      session.answer = Completer();
      await _pick(t, "Ignore on Matrix");
      await t.pumpAndSettle();
      await t.tap(find.text("Ignore"));
      await t.pumpAndSettle();
      await away();
      await t.pumpAndSettle();
      t.takeAnnouncements();
      check(heard().evaluate()).isEmpty();
      session.answer!.complete();
      await t.pump();
      await t.pump();
      check(heard().evaluate()).length.equals(1);
      check(t.takeAnnouncements()).isEmpty();
      // It is only there to be read out.
      await t.pump(const Duration(seconds: 10));
      await t.pumpAndSettle();
      check(heard().evaluate()).isEmpty();
      session.answer = null;
    }
    reader.dispose();
  });
}
