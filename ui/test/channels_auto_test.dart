import "package:checks/checks.dart";
import "package:flutter/gestures.dart" show PointerDeviceKind;
import "package:flutter/semantics.dart" show SemanticsHandle, SemanticsNode;
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_contacts/loom_contacts.dart";
import "package:loom_ui_shell/src/app/app.dart";
import "package:loom_ui_shell/src/features/conversation/presentation/conversation_page.dart";
import "package:loom_ui_shell/src/features/openbubbles/application/network.dart"
    show localIMessageProvider;
import "package:loom_ui_shell/src/features/people/application/address_book.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/session/application/account.dart";
import "package:loom_ui_shell/src/features/session/domain/session.dart";
import "package:loom_ui_shell/src/features/settings/application/control.dart";
import "package:loom_ui_shell/src/shared/storage.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

/// #42: rooms go to Channels by themselves. The tab says when one is unread,
/// Chats says once that chats left it, and an upgraded room keeps the place
/// it was given by hand.
void main() {
  const remy = "!remy-chat:example.org";
  const nora = "!nora-chat:example.org";
  const theo = "!theo-matrix:example.org";
  const phone = Size(420, 2400);
  const desk = Size(683, 900);

  Future<void> start(
    WidgetTester t,
    MockLoom session, {
    Size size = phone,
    SharedPreferences? prefs,
    bool still = false,
  }) async {
    t.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        // Another start of the app, not another build of this one.
        key: UniqueKey(),
        overrides: [
          ...previewOverrides(session),
          if (prefs != null) deviceSettingsProvider.overrideWithValue(prefs),
        ],
        child: Builder(
          builder: (c) => MediaQuery(
            data: MediaQueryData.fromView(View.of(c))
                .copyWith(disableAnimations: still),
            child: const LoomApp(),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  Iterable<String> channelRooms(MockLoom session) => [
    for (final Contact p in session.book.contacts)
      if (p.kind == Kind.channels) p.routes.first.roomId,
  ];

  /// A preview in which every channel has been read.
  Future<MockLoom> allRead({Map<String, Network> placed = const {}}) async {
    final session = MockLoom(placed: placed);
    for (final String room in [...channelRooms(session), ...placed.keys]) {
      await session.markRead(roomId: room);
    }
    return session;
  }

  group("the Channels tab's dot", () {
    /// What the tab says to a screen reader.
    String said(WidgetTester t, Finder tab) => [
      for (final SemanticsNode node in _nodes(t.getSemantics(tab))) node.label,
    ].join("\n");

    for (final (String layout, Size size) in [
      ("bar", phone),
      ("panel beside the rail", desk),
    ]) {
      testWidgets(
        "shows in the $layout while an unmuted channel is unread",
        (t) async {
          final SemanticsHandle semantics = t.ensureSemantics();
          final MockLoom session = await allRead();
          final String room = channelRooms(session).first;
          await start(t, session, size: size);
          if (size == desk) {
            await t.tap(
              find.byTooltip("Find a chat"),
              kind: PointerDeviceKind.mouse,
            );
            await t.pumpAndSettle();
          }
          final Finder tab = size == desk
              ? find.widgetWithText(ChoiceChip, "Channels")
              : find.byTooltip("Channels");
          final Finder chats = size == desk
              ? find.widgetWithText(ChoiceChip, "Chats")
              : find.byTooltip("Chats");
          final Size before = t.getSize(tab);
          check(said(t, tab)).not((s) => s.contains("Unread"));

          await session.markUnread(roomId: room);
          await t.pumpAndSettle();
          check(said(t, tab)).contains("Unread");
          check(said(t, chats)).not((s) => s.contains("Unread"));
          check(t.getSize(tab), because: "no room of its own").equals(before);

          await session.setMuted(roomId: room, on: true);
          await t.pumpAndSettle();
          check(
            said(t, tab),
            because: "muted",
          ).not((s) => s.contains("Unread"));

          await session.setMuted(roomId: room, on: false);
          await t.pumpAndSettle();
          check(said(t, tab)).contains("Unread");
          await session.markRead(roomId: room);
          await t.pumpAndSettle();
          check(said(t, tab), because: "read").not((s) => s.contains("Unread"));
          semantics.dispose();
        },
        variant: size == desk
            ? const TargetPlatformVariant({TargetPlatform.linux})
            : const TargetPlatformVariant({TargetPlatform.android}),
      );
    }

    testWidgets(
      "shows on the rail with no panel open, beside its count of chats",
      (t) async {
        final SemanticsHandle semantics = t.ensureSemantics();
        final MockLoom session = await allRead();
        final String room = channelRooms(session).first;
        // So short that most chats are not on the rail.
        await start(t, session, size: const Size(683, 480));
        final Finder dot = find.bySemanticsLabel("Unread in Channels");
        final Finder count = find.bySemanticsLabel(RegExp("more unread"));
        final Finder button = find.byTooltip("Find a chat");
        check(find.byType(ChoiceChip), because: "no panel").findsNothing();
        check(dot).findsNothing();
        // An unread chat is the count's, not the dot's.
        await session.markUnread(roomId: remy);
        await t.pumpAndSettle();
        check(dot).findsNothing();

        await session.markUnread(roomId: room);
        await t.pumpAndSettle();
        check(dot).findsOne();
        check(find.byType(ChoiceChip)).findsNothing();
        check(t.getRect(dot).overlaps(t.getRect(button))).isTrue();
        check(count).findsOne();
        check(t.getRect(dot).overlaps(t.getRect(count))).isFalse();

        await session.setMuted(roomId: room, on: true);
        await t.pumpAndSettle();
        // What a screen reader has: the finder above remembers a faded label.
        final SemanticsFinder said = find.semantics.byLabel(
          "Unread in Channels",
        );
        check(said.evaluate(), because: "muted").isEmpty();
        await session.setMuted(roomId: room, on: false);
        await t.pumpAndSettle();
        check(said.evaluate()).length.equals(1);
        // It is in the way of nothing.
        await t.tapAt(t.getCenter(dot), kind: PointerDeviceKind.mouse);
        await t.pumpAndSettle();
        check(find.byType(ChoiceChip)).findsExactly(2);
        semantics.dispose();
      },
      variant: const TargetPlatformVariant({TargetPlatform.linux}),
    );

    testWidgets("an unread chat is not an unread channel", (t) async {
      final SemanticsHandle semantics = t.ensureSemantics();
      final MockLoom session = await allRead();
      await start(t, session);
      await session.markUnread(roomId: remy);
      await t.pumpAndSettle();
      check(said(t, find.byTooltip("Channels")))
          .not((s) => s.contains("Unread"));
      semantics.dispose();
    });

    testWidgets("more unread channels build nothing again", (t) async {
      final MockLoom session = await allRead();
      final [String first, String second, ...] = channelRooms(session).toList();
      await start(t, session);
      Future<Set<String>> built(Future<void> Function() change) async {
        final names = <String>{};
        debugOnRebuildDirtyWidget = (e, _) =>
            names.add("${e.widget.runtimeType}");
        try {
          await change();
          await t.pumpAndSettle();
        } finally {
          debugOnRebuildDirtyWidget = null;
        }
        return names;
      }

      final Set<String> one = await built(
        () => session.markUnread(roomId: first),
      );
      check(one).contains("_ChannelsDot");
      for (final Set<String> names in [
        one,
        await built(() => session.markUnread(roomId: second)),
      ]) {
        check(names).not((n) => n.contains("_Toolbar"));
        check(names).not((n) => n.contains("Inbox"));
        check(names).not((n) => n.contains("_InboxList"));
        if (!identical(names, one)) {
          check(names).not((n) => n.contains("_ChannelsDot"));
        }
      }
    });
  });

  group("the notice in Chats", () {
    final Finder notice = find.textContaining("in Channels now");
    late SharedPreferences prefs;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
    });

    /// The core's next word on the rooms, with nothing new about them.
    Future<void> again(WidgetTester t, MockLoom session) async {
      await session.setMuted(roomId: nora, on: true);
      await session.setMuted(roomId: nora, on: false);
      await t.pumpAndSettle();
    }

    /// Loom learns that Remy's chat is a space's room.
    Future<void> moves(
      WidgetTester t,
      MockLoom session, [
      Network network = Network.matrix,
    ]) async {
      session.placed[remy] = network;
      await again(t, session);
    }

    testWidgets("comes when a chat leaves by itself, once", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      check(find.text("Remy Diaz")).findsOne();
      check(notice).findsNothing();

      await moves(t, session);
      check(find.text("Remy Diaz")).findsNothing();
      check(notice).findsOne();
      // It says how to have one back, in the words for this device.
      check(find.textContaining("Long-press one to move it back")).findsOne();

      // It is Chats' alone, and still there on coming back.
      await t.tap(find.byTooltip("Channels"));
      await t.pumpAndSettle();
      check(notice).findsNothing();
      await t.tap(find.byTooltip("Chats"));
      await t.pumpAndSettle();
      check(notice).findsOne();

      await t.tap(find.byTooltip("Dismiss"));
      await t.pumpAndSettle();
      check(notice).findsNothing();
      session.placed[nora] = Network.telegram;
      await again(t, session);
      check(find.text("Nora James")).findsNothing();
      check(notice, because: "it was said").findsNothing();

      // Another start, and a chat leaves again.
      final next = MockLoom(placed: {});
      await start(t, next, prefs: prefs);
      check(notice).findsNothing();
      await moves(t, next);
      check(notice).findsNothing();
    });

    testWidgets("does not come back after a restart, dismissed or not", (
      t,
    ) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      await moves(t, session);
      check(notice).findsOne();
      await start(
        t,
        MockLoom(placed: const {remy: Network.matrix}),
        prefs: prefs,
      );
      check(notice).findsNothing();
    });

    // A server that never said how many are in a room, and a Loom that now
    // counts them itself: many chats go at once, before anything is synced.
    test("comes when an update moves chats the saved list had", () async {
      // An app that starts with what the last one saved on the device.
      Future<Object?> run(Map<String, Network> placed) async {
        final session = MockLoom(placed: placed);
        final container = ProviderContainer.test(
          overrides: [
            accountProvider.overrideWithBuild((_, _) => session),
            deviceSettingsProvider.overrideWithValue(prefs),
            cacheStorageProvider.overrideWithValue(PrefsStorage(prefs)),
            localIMessageProvider.overrideWithValue(false),
          ],
        )..listen(addressBookProvider(session), (_, _) {});
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final AddressBook book = container.read(addressBookProvider(session));
        check(book.cards).isNotEmpty();
        final Object? said = container
            .read(controlProvider(session))
            .local(chatsLeftKey, null);
        container.dispose();
        return said;
      }

      check(await run({})).isNull();
      check(await run({remy: Network.matrix, nora: Network.matrix}))
          .equals("due");
    });

    testWidgets("an update leaves a chat where it was put by hand", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      final AddressBook book = ProviderScope.containerOf(
        t.element(find.byType(LoomApp)),
      ).read(addressBookProvider(session));
      final String remys = book.store.root(book.sources[remy]!);
      final String theos = book.store.root(book.sources[theo]!);
      await book.setChannel(remys, on: false);
      await book.setChannel(theos, on: true);
      await t.pumpAndSettle();
      await moves(t, session);
      Kind kind(String id) => book.cards.firstWhere((c) => c.id == id).kind;
      check(kind(remys)).equals(Kind.chats);
      check(kind(theos)).equals(Kind.channels);
      check(find.text("Remy Diaz")).findsOne();
      check(notice, because: "nothing moved by itself").findsNothing();
    });

    testWidgets("waits for Chats when the chat left on another tab", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      await t.tap(find.byTooltip("Channels"));
      await t.pumpAndSettle();
      await moves(t, session);
      check(notice).findsNothing();
      // Not seen yet, so a restart does not lose it.
      await start(
        t,
        MockLoom(placed: const {remy: Network.matrix}),
        prefs: prefs,
      );
      check(notice).findsOne();
    });

    Future<void> restart(WidgetTester t, {Size size = phone}) => start(
      t,
      MockLoom(placed: const {remy: Network.matrix}),
      prefs: prefs,
      size: size,
    );

    testWidgets("is not said under an open chat", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      await t.tap(find.text("Nora James").first);
      await t.pumpAndSettle();
      await moves(t, session);
      check(notice.hitTestable()).findsNothing();
      // Nor when the app opens at a chat, with the list built under it.
      t.platformDispatcher.defaultRouteNameTestValue = "/room/$nora";
      addTearDown(t.platformDispatcher.clearDefaultRouteNameTestValue);
      await restart(t);
      check(find.byType(Conversation)).findsOne();
      check(notice.hitTestable()).findsNothing();
      t.platformDispatcher.defaultRouteNameTestValue = "/";
      await restart(t);
      check(notice.hitTestable()).findsOne();
      // Now it was.
      await restart(t);
      check(notice).findsNothing();
    });

    testWidgets("is said once the chat over it closes", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      await t.tap(find.text("Nora James").first);
      await t.pumpAndSettle();
      await moves(t, session);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      check(notice.hitTestable()).findsOne();
      await restart(t);
      check(notice).findsNothing();
    });

    testWidgets("is not said while the list is scrolled past it, but once it "
        "is scrolled back to", (t) async {
      const short = Size(420, 500);
      for (final back in [false, true]) {
        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
        final session = MockLoom(placed: {});
        await start(t, session, prefs: prefs, size: short);
        // Past it, and near enough for it to be built.
        final ScrollPosition list = Scrollable.of(
          t.element(find.byType(SliverToBoxAdapter).first),
        ).position..jumpTo(260);
        await t.pumpAndSettle();
        await moves(t, session);
        check(list.pixels).equals(260);
        check(notice.hitTestable()).findsNothing();
        if (back) {
          list.jumpTo(0);
          await t.pumpAndSettle();
          check(notice.hitTestable()).findsOne();
        }
        await restart(t, size: short);
        check(notice).findsExactly(back ? 0 : 1);
      }
    });

    testWidgets("is not said while the app is in the background", (t) async {
      final session = MockLoom(placed: {});
      await start(t, session, prefs: prefs);
      final List<AppLifecycleState> away = [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]..forEach(t.binding.handleAppLifecycleStateChanged);
      await moves(t, session);
      for (final AppLifecycleState state in [
        ...away.reversed.skip(1),
        AppLifecycleState.resumed,
      ]) {
        check(prefs.getKeys().any((k) => "${prefs.get(k)}".contains("said")))
            .isFalse();
        t.binding.handleAppLifecycleStateChanged(state);
      }
      await t.pumpAndSettle();
      check(notice.hitTestable()).findsOne();
      await restart(t);
      check(notice).findsNothing();
    });

    testWidgets("says nothing when nothing moved by itself", (t) async {
      // Rooms that were channels from the start.
      final session = MockLoom(placed: {nora: Network.matrix});
      await start(t, session, prefs: prefs);
      await again(t, session);
      check(notice).findsNothing();

      // Moved by hand.
      final AddressBook book = ProviderScope.containerOf(
        t.element(find.byType(LoomApp)),
      ).read(addressBookProvider(session));
      await book.setChannel(book.store.root(book.sources[theo]!), on: true);
      await t.pumpAndSettle();
      check(notice).findsNothing();

      // A server's own channel, which has no way back to offer.
      await moves(t, session, Network.slack);
      check(find.text("Remy Diaz")).findsNothing();
      check(notice).findsNothing();
    });

    testWidgets("opens and closes frame by frame, or at once with reduced "
        "motion", (t) async {
      for (final still in [false, true]) {
        SharedPreferences.setMockInitialValues({});
        final session = MockLoom(placed: {});
        await start(
          t,
          session,
          prefs: await SharedPreferences.getInstance(),
          still: still,
        );
        double top() => t.getTopLeft(find.text("Nora James").first).dy;
        await moves(t, session);
        final double open = top();
        await t.tap(find.byTooltip("Dismiss"));
        final tops = <double>[];
        for (var i = 0; i < 80; i++) {
          await t.pump(const Duration(milliseconds: 8));
          tops.add(top());
        }
        check(tops.last).isLessThan(open - 40);
        final double most = [
          for (final (i, y) in tops.indexed) (i == 0 ? open : tops[i - 1]) - y,
        ].reduce((a, b) => a > b ? a : b);
        if (still) {
          check(most).equals(open - tops.last);
        } else {
          check(most, because: "no jump").isLessThan(12);
        }
      }
    });
  });

  group("an upgraded room", () {
    Future<AddressBook> book(WidgetTester t, MockLoom session) async {
      await start(t, session);
      final ProviderContainer scope = ProviderScope.containerOf(
        t.element(find.byType(LoomApp)),
      );
      final AddressBook book = scope.read(addressBookProvider(session));
      return book;
    }

    String id(AddressBook b, String room) => b.store.root(b.sources[room]!);
    Object? choice(AddressBook b, String room) =>
        b.store.get("channel/${id(b, room)}");

    for (final on in [true, false]) {
      testWidgets("takes the choice of ${on ? "Channels" : "Chats"} along", (
        t,
      ) async {
        final session = MockLoom(
          placed: {
            if (!on) nora: Network.matrix,
            if (!on) remy: Network.matrix,
          },
        );
        final AddressBook b = await book(t, session);
        await b.setChannel(id(b, remy), on: on);
        await t.pumpAndSettle();
        check(choice(b, nora)).isNull();

        session.moveRoom(remy, to: nora);
        await t.pumpAndSettle();
        check(choice(b, nora)).equals(on);
        check(b.cards.firstWhere((p) => p.id == id(b, nora)).kind)
            .equals(on ? Kind.channels : Kind.chats);
        check(choice(b, remy), because: "the old room's own").equals(on);

        // A later choice for the new room is its own.
        await b.setChannel(id(b, nora), on: !on);
        await t.pumpAndSettle();
        session.moveRoom(remy, to: nora);
        await t.pumpAndSettle();
        check(choice(b, nora)).equals(!on);
      });
    }

    testWidgets("keeps a choice made for the new room before", (t) async {
      final session = MockLoom();
      final AddressBook b = await book(t, session);
      await b.setChannel(id(b, nora), on: false);
      await b.setChannel(id(b, remy), on: true);
      session.moveRoom(remy, to: nora);
      await t.pumpAndSettle();
      check(choice(b, nora)).equals(false);
    });

    testWidgets("loses to a choice another device made for the new room", (
      t,
    ) async {
      final session = MockLoom();
      final AddressBook b = await book(t, session);
      await b.setChannel(id(b, remy), on: true);
      // Made before this device carried its own over, and heard of after.
      final other = ContactStore(clock: () => 5)
        ..put("channel/${id(b, nora)}", false);
      session.moveRoom(remy, to: nora);
      await t.pumpAndSettle();
      check(choice(b, nora)).equals(true);
      b.store.merge(other.encode());
      check(choice(b, nora)).equals(false);
    });

    testWidgets("takes nothing along until both rooms say so", (t) async {
      final session = MockLoom()..unconfirmed.add(remy);
      final AddressBook b = await book(t, session);
      await b.setChannel(id(b, remy), on: true);
      session.moveRoom(remy, to: nora);
      await t.pumpAndSettle();
      check(choice(b, nora)).isNull();
      session.unconfirmed.clear();
      session.moveRoom(remy, to: nora);
      await t.pumpAndSettle();
      check(choice(b, nora)).equals(true);
    });
  });
}

Iterable<SemanticsNode> _nodes(SemanticsNode node) sync* {
  yield node;
  final under = <SemanticsNode>[];
  node.visitChildren((n) {
    under.add(n);
    return true;
  });
  for (final n in under) {
    yield* _nodes(n);
  }
}
