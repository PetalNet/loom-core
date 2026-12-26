import "dart:async";

import "package:checks/checks.dart";
import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:flutter/rendering.dart" show RenderParagraph;
import "package:flutter/services.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/app/theme.dart";
import "package:loom_ui_shell/src/features/conversation/application/timeline.dart";
import "package:loom_ui_shell/src/features/conversation/application/timeline_view.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/timeline_divider.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/shared/clock.dart";
import "package:material_ui/material_ui.dart";

Event _event(
  String id,
  String room,
  DateTime time, {
  String? body,
  Delivery delivery = Delivery.received,
}) => Event(
  id: id,
  roomId: room,
  body: body ?? id,
  time: time,
  delivery: delivery,
  eventId: id,
  sender: "@robin:x",
  senderName: "Robin",
);

/// A chat whose history starts when [reached] says so.
class _Session extends MockLoom {
  Completer<bool> reached = Completer<bool>();
  int pages = 0;
  @override
  Future<bool> paginateBack({required String roomId, required int count}) {
    pages++;
    return reached.future;
  }
}

class _Events extends Notifier<List<Event>> {
  @override
  List<Event> build() => const [];
  // A method, as a notifier's only public state is [state].
  // ignore: use_setters_to_change_properties
  void show(List<Event> next) => state = next;
}

class _Today extends Notifier<DateTime> {
  @override
  DateTime build() => DateTime.now();
  // A method, as a notifier's only public state is [state].
  // ignore: use_setters_to_change_properties
  void turn(DateTime next) => state = next;
}

final _today = NotifierProvider<_Today, DateTime>(_Today.new);

final _events = NotifierProvider<_Events, List<Event>>(_Events.new);

void main() {
  final monday = DateTime(2025, 3, 3, 12);
  final tuesday = DateTime(2025, 3, 4, 12);

  Future<
    ({
      ProviderContainer container,
      _Session session,
      Contact person,
      List<String> rooms,
    })
  >
  open(
    WidgetTester t, {
    double width = 420,
    Map<String, ReadMarker> readUpTo = const {},
  }) async {
    await t.binding.setSurfaceSize(Size(width, 1200));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final session = _Session()..readUpTo.addAll(readUpTo);
    final Contact person = session.book.contacts.firstWhere(
      (p) => p.id == "ines",
    );
    final container = ProviderContainer.test(
      overrides: [
        ...previewOverrides(session),
        nowProvider(Tick.day).overrideWith((ref) => ref.watch(_today)),
        mergedConversationProvider(
          session,
          person.id,
        ).overrideWith((ref) => AsyncData(ref.watch(_events).toIList())),
      ],
    );
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Conversation(
            person: person,
            initialRoom: person.routes.first.roomId,
          ),
        ),
      ),
    );
    await t.pump();
    return (
      container: container,
      session: session,
      person: person,
      rooms: [for (final r in person.routes) r.roomId],
    );
  }

  /// The timeline top to bottom: "-" and what it says for a divider, or the
  /// text of a row.
  List<String> read(WidgetTester t, Set<String> bodies) {
    final all = <(double, String)>[
      for (final e in find.byType(TimelineDivider).evaluate())
        if (e.widget case final TimelineDivider d)
          (
            t.getCenter(find.byWidget(d)).dy,
            "- ${[if (d.fresh) "New", ?d.start?.text, ?d.network?.label, ?d.day].join(" · ")}",
          ),
      for (final b in bodies)
        for (final e in find.text(b).evaluate())
          (t.getCenter(find.byWidget(e.widget)).dy, b),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final (_, text) in all) text];
  }

  // The core drops what it has loaded when the ignore list changes (#252).
  testWidgets("an open chat that empties loads again", (t) async {
    final ({
      ProviderContainer container,
      Contact person,
      List<String> rooms,
      _Session session,
    })
    chat = await open(t);
    chat.session.reached.complete(true);
    final List<Event> all = [_event("one", chat.rooms.first, monday)];
    chat.container.read(_events.notifier).show(all);
    await t.pumpAndSettle();
    final int before = chat.session.pages;
    chat.container.read(_events.notifier).show(const []);
    await t.pump();
    await t.pump();
    check(chat.session.pages).isGreaterThan(before);
    chat.container.read(_events.notifier).show(all);
    await t.pumpAndSettle();
    check(find.text("one")).findsOne();
  });

  // A chat with another network's messages in it does not empty: only this
  // room's go.
  testWidgets("a room that empties beside another loads again", (t) async {
    final ({
      ProviderContainer container,
      Contact person,
      List<String> rooms,
      _Session session,
    })
    chat = await open(t);
    chat.session.reached.complete(true);
    final Event other = _event("two", chat.rooms[1], tuesday);
    chat.container.read(_events.notifier).show([
      _event("one", chat.rooms.first, monday),
      other,
    ]);
    await t.pumpAndSettle();
    final int before = chat.session.pages;
    chat.container.read(_events.notifier).show([other]);
    await t.pump();
    await t.pump();
    check(chat.session.pages).isGreaterThan(before);
    await t.pumpAndSettle();
  });

  testWidgets("a chat that empties while a page loads is read again after it", (
    t,
  ) async {
    final ({
      ProviderContainer container,
      Contact person,
      List<String> rooms,
      _Session session,
    })
    chat = await open(t);
    chat.container.read(_events.notifier).show([
      _event("one", chat.rooms.first, monday),
    ]);
    await t.pump();
    final int before = chat.session.pages;
    check(before).isGreaterThan(0);
    chat.container.read(_events.notifier).show(const []);
    await t.pump();
    await t.pump();
    check(chat.session.pages).equals(before);
    // What the page was asked for is gone: its answer says nothing of where
    // the history starts now.
    final Completer<bool> running = chat.session.reached;
    chat.session.reached = Completer<bool>();
    running.complete(true);
    await t.pump();
    await t.pump();
    check(chat.session.pages).isGreaterThan(before);
    chat.session.reached.complete(true);
    await t.pumpAndSettle();
  });

  // Three rows, the middle one drawn four ways, over every change of
  // network and day between them, with and without the start of history.
  for (final start in [false, true]) {
    testWidgets("no two dividers ever touch (start loaded: $start)", (t) async {
      final ({
        ProviderContainer container,
        Contact person,
        List<String> rooms,
        _Session session,
      })
      chat = await open(t);
      final [String a, String b, ...] = chat.rooms;
      const bodies = {"one", "two", "three"};
      if (start) chat.session.reached.complete(true);
      final TimelineView view = chat.container.read(
        timelineViewProvider(chat.session, chat.person.id).notifier,
      );
      for (final middle in ["message", "notice", "blank", "hidden"]) {
        view
          ..hide((a, "two"), hidden: middle == "hidden")
          ..hide((b, "two"), hidden: middle == "hidden");
        for (final (room2, day2, room3, day3) in [
          for (final room2 in [a, b])
            for (final day2 in [0, 1])
              for (final room3 in [a, b])
                for (final day3 in [day2, day2 + 1]) (room2, day2, room3, day3),
        ]) {
          chat.container.read(_events.notifier).show([
            _event("one", a, monday),
            _event(
              "two",
              room2,
              monday.add(Duration(days: day2, hours: 1)),
              body: middle == "blank" ? " " : null,
              delivery: middle == "notice" || middle == "blank"
                  ? Delivery.system
                  : Delivery.received,
            ),
            _event("three", room3, monday.add(Duration(days: day3, hours: 2))),
          ]);
          await t.pump();
          await t.pump(const Duration(seconds: 1));
          final List<String> rows = read(t, bodies);
          final reason = "$middle $room2 $day2 $room3 $day3: $rows";
          final bool shown = middle == "message" || middle == "notice";
          check(
            because: reason,
            rows.where((r) => !r.startsWith("- ")),
          ).deepEquals(["one", if (shown) "two", "three"]);
          // Every divider has a message right under it.
          check(because: reason, rows.first).startsWith("- ");
          check(because: reason, rows.last).equals("three");
          for (var i = 1; i < rows.length; i++) {
            check(
              because: reason,
              rows[i].startsWith("- ") && rows[i - 1].startsWith("- "),
            ).isFalse();
          }
          check(
            because: reason,
            rows.first.startsWith("- Start of conversation"),
          ).equals(start);
          check(
            because: reason,
            rows.skip(1).where((r) => r.contains("Start of")),
          ).isEmpty();
          // Each change is said, however the middle row is drawn.
          final int days = {0, if (shown) day2, day3}.length;
          check(
            because: reason,
            rows.where((r) => r.contains("2025")).length,
          ).equals(days);
          // Nothing else in the timeline draws a line.
          check(find.byType(Divider))
              .findsExactly(2 * rows.where((r) => r.startsWith("- ")).length);
        }
      }
    });
  }

  testWidgets("the start moves with the oldest message", (t) async {
    final ({
      ProviderContainer container,
      Contact person,
      List<String> rooms,
      _Session session,
    })
    chat = await open(t);
    final [String a, String b, ...] = chat.rooms;
    final _Events events = chat.container.read(_events.notifier);
    final (Event one, Event two, Event three) = (
      _event("one", a, monday),
      _event("two", b, tuesday),
      _event("three", b, tuesday.add(const Duration(hours: 1))),
    );
    const bodies = {"one", "two", "three"};
    Future<List<String>> show(List<Event> next) async {
      events.show(next);
      await t.pump();
      await t.pump(const Duration(seconds: 1));
      return read(t, bodies);
    }

    const chatName = "Google Chat";
    check(await show([two, three]))
        .deepEquals(["- Discord · Mar 4, 2025", "two", "three"]);
    // Older history arrives above without moving what is on screen.
    final Offset before = t.getTopLeft(find.text("three"));
    check(await show([one, two, three])).deepEquals([
      "- $chatName · Mar 3, 2025",
      "one",
      "- Discord · Mar 4, 2025",
      "two",
      "three",
    ]);
    check(t.getTopLeft(find.text("three"))).equals(before);
    chat.session.reached.complete(true);
    check(await show([one, two, three])).deepEquals([
      "- Start of conversation · $chatName · Mar 3, 2025",
      "one",
      "- Discord · Mar 4, 2025",
      "two",
      "three",
    ]);
    check(t.getTopLeft(find.text("three"))).equals(before);
    // The first message goes away, and the next one takes the start.
    chat.container
        .read(timelineViewProvider(chat.session, chat.person.id).notifier)
        .hide((a, "one"));
    check(await show([one, two, three])).deepEquals([
      "- Start of conversation · Discord · Mar 4, 2025",
      "two",
      "three",
    ]);
  });

  testWidgets("a chat left open past midnight stops saying Today", (t) async {
    final ({
      ProviderContainer container,
      Contact person,
      List<String> rooms,
      _Session session,
    })
    chat = await open(t);
    final _Today today = chat.container.read(_today.notifier)..turn(monday);
    chat.container.read(_events.notifier).show([
      _event("one", chat.rooms.first, monday),
    ]);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    check(read(t, {"one"})).deepEquals(["- Google Chat · Today", "one"]);
    today.turn(tuesday);
    await t.pump();
    check(read(t, {"one"})).deepEquals(["- Google Chat · Monday", "one"]);
  });

  test("a chat on one network names only the start and the day", () {
    final Event one = _event("one", "!a", monday);
    final Event two = _event(
      "two",
      "!a",
      monday.add(const Duration(minutes: 1)),
    );
    check(gapAbove(null, one, merged: false, start: conversationStart)).equals((
      start: conversationStart,
      network: false,
      day: true,
      fresh: false,
    ));
    check(gapAbove(one, two, merged: false, start: conversationStart)).isNull();
  });

  group("the New line", () {
    // The line is placed, and cleared, on the frame after the snapshot that
    // calls for it, and moves from there.
    Future<void> placed(WidgetTester t) async {
      await t.pump();
      await t.pump();
    }

    Event at(int minute, {String room = "!a", bool mine = false}) => _event(
      "m$minute",
      room,
      monday.add(Duration(minutes: minute)),
      delivery: mine ? Delivery.sent : Delivery.received,
    );
    const ReadMarker read1 = (eventId: "m1", time: null);
    // The room the chat under test opens on.
    String firstRoom() => MockLoom().book.contacts
        .firstWhere((p) => p.id == "ines")
        .routes
        .first
        .roomId;

    test("sits above the first message from someone else since", () {
      final List<Event> list = [at(0), at(1), at(2, mine: true), at(3), at(4)];
      check(newLineAbove(list, {"!a": read1})).equals((above: ("!a", "m3")));
    });

    test("is not drawn when everything is read", () {
      check(newLineAbove([at(0), at(1)], {"!a": read1})).equals((above: null));
      // Only this account wrote since.
      check(newLineAbove([at(1), at(2, mine: true)], {"!a": read1}))
          .equals((above: null));
      // A chat the server holds no marker for.
      check(newLineAbove([at(0), at(1)], const {})).equals((above: null));
    });

    test("waits for history to reach back to the marker", () {
      check(newLineAbove([at(2), at(3)], {"!a": read1})).isNull();
      check(newLineAbove(const [], {"!a": read1})).isNull();
    });

    test("a marker on an event no row shows is placed by its time", () {
      // Read up to a reaction sent between the second and third messages.
      final ReadMarker reaction = (
        eventId: r"$reaction",
        time: monday.add(const Duration(minutes: 1, seconds: 30)),
      );
      final List<Event> list = [at(0), at(1), at(2), at(3)];
      check(newLineAbove(list, {"!a": reaction})).equals((above: ("!a", "m2")));
      // History that starts after it can't say what came before.
      check(newLineAbove(list.sublist(2), {"!a": reaction})).isNull();
      // Without a time there is nothing to go by.
      check(newLineAbove(list, {"!a": (eventId: r"$reaction", time: null)}))
          .isNull();
    });

    test("each room of a merged chat goes by its own marker", () {
      final List<Event> list = [
        at(0),
        at(1, room: "!b"),
        at(2),
        at(3, room: "!b"),
        at(4),
      ];
      check(
        newLineAbove(list, {
          "!a": (eventId: "m2", time: null),
          "!b": (eventId: "m1", time: null),
        }),
      ).equals((above: ("!b", "m3")));
    });

    test("is one divider with the day, and never the start", () {
      final Event one = _event("one", "!a", monday);
      final Event two = _event("two", "!a", tuesday);
      check(gapAbove(one, two, merged: false, fresh: true))
          .equals((start: null, network: false, day: true, fresh: true));
      check(
        gapAbove(
          one,
          _event("three", "!a", monday),
          merged: false,
          fresh: true,
        ),
      ).equals((start: null, network: false, day: false, fresh: true));
      check(
        gapAbove(
          null,
          one,
          merged: false,
          start: conversationStart,
          fresh: true,
        ),
      ).equals((
        start: conversationStart,
        network: false,
        day: true,
        fresh: false,
      ));
    });

    for (final reduced in [false, true]) {
      testWidgets(
        "follows the server's marker and clears on sending (reduced motion: $reduced)",
        (t) async {
          t.platformDispatcher.accessibilityFeaturesTestValue =
              FakeAccessibilityFeatures(disableAnimations: reduced);
          addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
          const bodies = {"one", "two", "three", "four", "mine"};
          final String room = firstRoom();
          final ({
            ProviderContainer container,
            Contact person,
            List<String> rooms,
            _Session session,
          })
          again = await open(t, readUpTo: {room: (eventId: "one", time: null)});
          final List<Event> events = [
            _event("one", room, monday),
            _event("two", room, monday.add(const Duration(minutes: 1))),
            _event("three", room, tuesday),
            _event("four", room, tuesday.add(const Duration(minutes: 1))),
          ];
          again.container.read(_events.notifier).show(events);
          await placed(t);
          await t.pump(const Duration(seconds: 1));
          check(read(t, bodies)).deepEquals([
            "- Google Chat · Mar 3, 2025",
            "one",
            "- New",
            "two",
            // The day and the line are never two dividers.
            "- Mar 4, 2025",
            "three",
            "four",
          ]);
          final TimelineDivider line = t.widget<TimelineDivider>(
            find.byWidgetPredicate((w) => w is TimelineDivider && w.fresh),
          );
          check(line.day).isNull();

          // Reading on does not move it; a later message does not either.
          again.container.read(_events.notifier).show([
            ...events,
            _event("five", room, tuesday.add(const Duration(minutes: 2))),
          ]);
          await placed(t);
          await t.pump(const Duration(seconds: 1));
          check(read(t, bodies).where((r) => r.startsWith("- New")))
              .deepEquals(["- New"]);

          // Sending clears it. The line folds away over a few frames, and
          // at once with reduced motion.
          again.container.read(_events.notifier).show([
            ...events,
            _event("five", room, tuesday.add(const Duration(minutes: 2))),
            _event(
              "mine",
              room,
              tuesday.add(const Duration(minutes: 3)),
              delivery: Delivery.sent,
            ),
          ]);
          await placed(t);
          await t.pump(const Duration(milliseconds: 100));
          final Finder fold = find.byWidgetPredicate(
            (w) => w is TimelineDivider && w.fresh,
          );
          if (reduced) {
            check(fold).findsNothing();
          } else {
            // Part closed: the rows around it are moving with it.
            final double height = t.getSize(find.byType(NewLineFold)).height;
            check(height).isGreaterThan(0);
            check(height).isLessThan(t.getSize(fold).height);
          }
          await t.pump(const Duration(seconds: 1));
          check(read(t, bodies)).deepEquals([
            "- Google Chat · Mar 3, 2025",
            "one",
            "two",
            "- Mar 4, 2025",
            "three",
            "four",
            "mine",
          ]);
        },
      );
    }

    testWidgets("shares the divider of the day it falls on", (t) async {
      final String room = firstRoom();
      final ({
        ProviderContainer container,
        Contact person,
        List<String> rooms,
        _Session session,
      })
      again = await open(t, readUpTo: {room: (eventId: "one", time: null)});
      again.container.read(_events.notifier).show([
        _event("one", room, monday),
        _event("two", room, tuesday),
        _event("three", room, tuesday.add(const Duration(minutes: 1))),
      ]);
      await placed(t);
      await t.pump(const Duration(seconds: 1));
      const bodies = {"one", "two", "three"};
      check(read(t, bodies)).deepEquals([
        "- Google Chat · Mar 3, 2025",
        "one",
        "- New · Mar 4, 2025",
        "two",
        "three",
      ]);
      // Once cleared, the day is still said.
      again.container
          .read(timelineViewProvider(again.session, again.person.id).notifier)
          .clearNew();
      await placed(t);
      await t.pump(const Duration(seconds: 1));
      check(read(t, bodies)).deepEquals([
        "- Google Chat · Mar 3, 2025",
        "one",
        "- Mar 4, 2025",
        "two",
        "three",
      ]);
    });

    testWidgets("is in the accent colour and reads as new messages", (t) async {
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(child: TimelineDivider(fresh: true, day: "Today")),
          ),
        ),
      );
      final ColorScheme scheme = Theme.of(
        t.element(find.byType(TimelineDivider)),
      ).colorScheme;
      check(t.widget<Text>(find.text("New · Today")).style?.color)
          .equals(scheme.primary);
      for (final Divider line in t.widgetList<Divider>(find.byType(Divider))) {
        check(line.color).equals(scheme.primary);
      }
      final SemanticsHandle semantics = t.ensureSemantics();
      check(find.bySemanticsLabel("New messages, Today")).findsOne();
      semantics.dispose();
    });
  });

  testWidgets("a New line on a row of its own closes without a jump", (
    t,
  ) async {
    Widget at({required bool shown}) => MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            NewLineFold(
              shown: shown,
              line: const SizedBox(height: 60, child: Text("New")),
              rest: const SizedBox(height: 44, child: Text("Wednesday")),
            ),
          ],
        ),
      ),
    );
    double height() => t.getSize(find.byType(NewLineFold)).height;
    await t.pumpWidget(at(shown: true));
    check(height()).equals(60);
    await t.pumpWidget(at(shown: false));
    double last = height();
    while (t.binding.hasScheduledFrame) {
      await t.pump(const Duration(milliseconds: 8));
      check(last - height()).isLessOrEqual(8);
      check(height()).isLessOrEqual(last);
      last = height();
    }
    check(last).equals(44);
    check(find.text("New")).findsNothing();
  });

  // Sizes are measured in the app's font.
  Future<void> loadFont(WidgetTester t) => t.runAsync(() async {
    final font = FontLoader(textFamily);
    for (final w in ["Regular", "Medium"]) {
      font.addFont(rootBundle.load("assets/SchibstedGrotesk-$w.ttf"));
    }
    await font.load();
  });

  const ({String label, SizedBox mark}) chatNetwork = (
    mark: SizedBox.square(dimension: 16),
    label: "Google Chat",
  );
  Future<void> divider(
    WidgetTester t,
    TimelineDivider child, {
    required double width,
    double scale = 1,
  }) => t.pumpWidget(
    MaterialApp(
      theme: ThemeData(fontFamily: textFamily),
      home: Scaffold(
        body: MediaQuery.withClampedTextScaling(
          minScaleFactor: scale,
          maxScaleFactor: scale,
          child: Center(
            // The timeline's own margin.
            child: SizedBox(width: width - 32, child: child),
          ),
        ),
      ),
    ),
  );
  List<RenderParagraph> texts(WidgetTester t) => t
      .renderObjectList<RenderParagraph>(
        find.descendant(
          of: find.byType(TimelineDivider),
          matching: find.byType(RichText),
        ),
      )
      .toList();

  testWidgets("a tight line shortens the start before the network", (t) async {
    await loadFont(t);
    const line = TimelineDivider(
      start: conversationStart,
      network: chatNetwork,
      day: "Mar 3, 2025",
    );
    await divider(t, line, width: 480);
    check(find.text("Start of conversation ·")).findsOne();
    for (final width in [360.0, 320.0]) {
      await divider(t, line, width: width);
      check(find.text("Start ·")).findsOne();
      check(find.text(" · Mar 3, 2025")).findsOne();
      check(texts(t).any((p) => p.didExceedMaxLines)).isFalse();
    }
    final SemanticsHandle semantics = t.ensureSemantics();
    check(
      find.bySemanticsLabel("Start of conversation, Google Chat, Mar 3, 2025"),
    ).findsOne();
    semantics.dispose();
  });

  testWidgets("the day is never cut, at any width or text size", (t) async {
    await loadFont(t);
    const ({String label, SizedBox mark}) long = (
      mark: SizedBox.square(dimension: 16),
      label: "A very long name for a work account on some network",
    );
    const ({Null short, String text}) elsewhere = (
      text: "Google Voice messages are on another device",
      short: null,
    );
    for (final ({String? short, String text})? start in [
      null,
      conversationStart,
      elsewhere,
    ]) {
      for (final ({String label, SizedBox mark})? network in [
        null,
        chatNetwork,
        long,
      ]) {
        for (final width in [320.0, 360.0, 420.0]) {
          for (final scale in [1.0, 1.3, 2.0, 3.0]) {
            await divider(
              t,
              TimelineDivider(
                start: start,
                network: network,
                day: "Mar 3, 2025",
              ),
              width: width,
              scale: scale,
            );
            final reason = "${start?.text} ${network?.label} $width $scale";
            check(because: reason, t.takeException()).isNull();
            for (final RenderParagraph p in texts(t)) {
              final String text = p.text.toPlainText();
              if (text == network?.label) continue;
              check(because: "$reason: $text", p.didExceedMaxLines).isFalse();
            }
            check(
              because: reason,
              texts(t).where((p) => p.text.toPlainText().contains("Mar 3")),
            ).length.equals(1);
          }
        }
      }
    }
  });
}
