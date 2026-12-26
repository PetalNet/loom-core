import "dart:async";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:checks/checks.dart";
import "package:flutter/foundation.dart";
import "package:flutter/gestures.dart" show PointerDeviceKind;
import "package:flutter/rendering.dart" show RenderRepaintBoundary;
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:loom_ui_shell/src/app/app.dart";
import "package:loom_ui_shell/src/features/inbox/presentation/moving_rows.dart";
import "package:loom_ui_shell/src/features/inbox/presentation/pin_drag.dart";
import "package:loom_ui_shell/src/features/inbox/presentation/swipe_row.dart";
import "package:loom_ui_shell/src/features/people/application/address_book.dart";
import "package:loom_ui_shell/src/features/preview/application/preview.dart";
import "package:loom_ui_shell/src/features/preview/data/mock_session.dart";
import "package:loom_ui_shell/src/features/settings/presentation/chat_preferences.dart"
    show SwipeChoice;
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";
import "package:shared_preferences/shared_preferences.dart";

/// Nothing in the inbox pops (#390): its rows, pins, chips and servers are
/// followed frame by frame while they change.
void main() {
  Future<void> app(
    WidgetTester t, {
    Size size = const Size(420, 900),
    bool still = false,
    MockLoom? session,
    Map<String, Object> saved = const {},
  }) async {
    SharedPreferences.setMockInitialValues(saved);
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ProviderScope(
        overrides: [...previewOverrides(session ?? MockLoom())],
        child: still
            ? Builder(
                builder: (c) => MediaQuery(
                  data: MediaQueryData.fromView(View.of(c))
                      .copyWith(disableAnimations: true),
                  child: const LoomApp(),
                ),
              )
            : const LoomApp(),
      ),
    );
    await t.pumpAndSettle();
  }

  Finder key(String name) => find.byKey(ValueKey(name));
  const frame = Duration(milliseconds: 8);

  Future<void> channels(
    WidgetTester t, {
    MockLoom? session,
    Size size = const Size(420, 2400),
    bool still = false,
  }) async {
    await app(t, size: size, session: session, still: still);
    await t.tap(find.byTooltip("Channels"));
    await t.pumpAndSettle();
  }

  group("rows", () {
    const height = 50.0;
    final built = <String>{};
    final scroll = ScrollController();
    setUp(built.clear);

    Widget list(List<String> ids, {Object scope = "", bool still = false}) =>
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: still),
            child: CustomScrollView(
              controller: scroll,
              slivers: [
                const SliverToBoxAdapter(child: SizedBox(height: 20)),
                MovingRows(
                  ids: ids,
                  scope: scope,
                  empty: const Text("empty"),
                  row: (id) {
                    built.add(id);
                    return _Row(id, key: ValueKey(id));
                  },
                ),
                const SliverToBoxAdapter(
                  child: SizedBox(key: ValueKey("after"), height: 10),
                ),
              ],
            ),
          ),
        );
    Finder row(String id) => find.byKey(ValueKey(id), skipOffstage: false).last;
    double top(WidgetTester t, String id) => t.getTopLeft(row(id)).dy;

    /// Where each of [ids] that has any of it on the screen is.
    Map<String, double> places(WidgetTester t, Iterable<String> ids) => {
      for (final id in ids)
        if (find.byKey(ValueKey(id), skipOffstage: false).evaluate().isNotEmpty)
          if (top(t, id) case final y when y > -height && y < 600) id: y,
    };
    double shown(WidgetTester t, String id) => t
        .widget<Opacity>(
          find.ancestor(of: row(id), matching: find.byType(Opacity)).first,
        )
        .opacity;

    /// Pumps until nothing moves, checking that no row of [ids] goes further
    /// in a frame than the change is fast, and returns where they were on
    /// every frame.
    Future<List<Map<String, double>>> follow(
      WidgetTester t,
      Iterable<String> ids, {
      double most = 14,
    }) async {
      final all = <Map<String, double>>[places(t, ids)];
      for (var i = 0; i < 40; i++) {
        await t.pump(frame);
        final Map<String, double> now = places(t, ids);
        for (final MapEntry(key: id, value: y) in now.entries) {
          if (all.last[id] case final before?) {
            check(
              because: "$id, frame $i",
              (y - before).abs(),
            ).isLessOrEqual(most);
          }
        }
        all.add(now);
      }
      check(t.hasRunningAnimations).isFalse();
      return all;
    }

    testWidgets("one that goes closes with those below it", (t) async {
      await t.pumpWidget(list(["a", "b", "c", "d"]));
      check(shown(t, "b")).equals(1);
      await t.pumpWidget(list(["a", "c", "d"]));
      check(places(t, ["a", "b", "c", "d"]))
          .deepEquals({"a": 20, "b": 70, "c": 120, "d": 170});
      double last = 120;
      for (var i = 0; i < 40; i++) {
        await t.pump(frame);
        final double y = top(t, "c");
        check(y).isLessOrEqual(last);
        check(last - y).isLessThan(14);
        last = y;
        check(top(t, "d")).isCloseTo(y + height, .001);
        check(t.getTopLeft(key("after")).dy).isCloseTo(y + 100, .001);
        check(top(t, "a")).equals(20);
        if (y == 70) {
          check(find.byKey(const ValueKey("b"))).findsNothing();
          continue;
        }
        // One value: as much of it shows as is open.
        check(shown(t, "b")).isCloseTo((y - 70) / height, .001);
      }
      check(last).equals(70);
      check(t.hasRunningAnimations).isFalse();
    });

    testWidgets("one that has gone takes no tap", (t) async {
      await t.pumpWidget(list(["a", "b", "c"]));
      _taps.clear();
      await t.tap(row("b"));
      check(_taps).deepEquals(["b"]);
      await t.pumpWidget(list(["a", "c"]));
      await t.pump(frame);
      await t.tapAt(const Offset(100, 80));
      check(_taps).deepEquals(["b"]);
      await t.pumpAndSettle();
    });

    testWidgets("one that goes while it glides takes the tap where it shows", (
      t,
    ) async {
      await t.pumpWidget(list(["a", "b", "c", "d"]));
      // It glides down over those that stay, and is archived on its way.
      await t.pumpWidget(list(["b", "c", "d", "a"]));
      for (var i = 0; i < 4; i++) {
        await t.pump(frame);
      }
      await t.pumpWidget(list(["b", "c", "d"]));
      await t.pump(frame);
      final Rect gone = t.getRect(row("a"));
      final Rect under = t.getRect(row("c"));
      final Rect both = gone.intersect(under);
      check(both.height).isGreaterThan(4);
      _taps.clear();
      await t.tapAt(both.center);
      check(_taps).isEmpty();
      // Beside it the live ones are as ever.
      await t.pumpAndSettle();
      await t.tap(row("c"));
      check(_taps).deepEquals(["c"]);
    });

    testWidgets("one that goes while it glides up takes the tap as well", (
      t,
    ) async {
      // A message lifts it over the others, and it is archived on its way.
      await t.pumpWidget(list(["a", "b", "c", "d"]));
      await t.pumpWidget(list(["d", "a", "b", "c"]));
      for (var i = 0; i < 4; i++) {
        await t.pump(frame);
      }
      await t.pumpWidget(list(["a", "b", "c"]));
      var crossed = 0;
      _taps.clear();
      for (var i = 0; i < 20; i++) {
        await t.pump(frame);
        if (row("d").evaluate().isEmpty) break;
        final Rect gone = t.getRect(row("d"));
        // As much of it as is still open.
        final shows = Rect.fromLTWH(
          gone.left,
          gone.top,
          gone.width,
          height * shown(t, "d"),
        );
        for (final id in ["a", "b", "c"]) {
          final Rect both = shows.intersect(t.getRect(row(id)));
          if (both.height < 2) continue;
          crossed++;
          await t.tapAt(both.center);
          check(because: "over $id, frame $i", _taps).isEmpty();
        }
      }
      check(crossed).isGreaterThan(3);
      await t.pumpAndSettle();
      for (final id in ["a", "b", "c"]) {
        await t.tap(row(id));
      }
      check(_taps).deepEquals(["a", "b", "c"]);
    });

    // Where rows cross, and where one that glides goes over one that stays.
    for (final (String name, List<String> next, List<String> pair) in [
      ("two that glide", ["6", "4", "1", "2", "3", "5"], ["4", "6"]),
      ("one that glides", ["4", "1", "2", "3", "5", "6"], ["4", "2"]),
    ]) {
      for (final gesture in ["tap", "hold", "swipe"]) {
        testWidgets("a $gesture where $name cross is for the one on top", (
          t,
        ) async {
          const ids = ["1", "2", "3", "4", "5", "6"];
          final got = <String>[];
          Color color(String id) =>
              Colors.primaries[ids.indexOf(id) * 3].shade500;
          Widget page(List<String> ids) => MaterialApp(
            home: RepaintBoundary(
              key: const ValueKey("page"),
              child: CustomScrollView(
                slivers: [
                  MovingRows(
                    ids: ids,
                    scope: "",
                    row: (id) => SwipeRow(
                      key: ValueKey(id),
                      left: SwipeChoice.archive,
                      right: SwipeChoice.archive,
                      run: (_) => got.add("swipe $id"),
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => got.add("tap $id"),
                        onLongPress: () => got.add("hold $id"),
                        child: ColoredBox(
                          color: color(id),
                          child: const SizedBox(
                            width: double.infinity,
                            height: height,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
          await t.pumpWidget(page(ids));
          await t.pumpWidget(page(next));
          double apart() => (top(t, pair[0]) - top(t, pair[1])).abs();
          for (var i = 0; i < 24 && apart() > 30; i++) {
            await t.pump(const Duration(milliseconds: 2));
          }
          check(apart())
            ..isGreaterThan(0)
            ..isLessOrEqual(30);
          final at = Offset(
            400,
            (top(t, pair[0]) + top(t, pair[1]) + height) / 2,
          );

          // Which one is seen there.
          final RenderRepaintBoundary seen = t.renderObject(key("page"));
          final ByteData pixels = (await t.runAsync<ByteData?>(() async {
            final ui.Image image = await seen.toImage();
            final ByteData? bytes = await image.toByteData();
            image.dispose();
            return bytes;
          }))!;
          final int pixel = (at.dy.floor() * 800 + at.dx.floor()) * 4;
          final String on = ids.singleWhere((id) {
            final int argb = color(id).toARGB32();
            return pixels.getUint8(pixel) == argb >> 16 & 255 &&
                pixels.getUint8(pixel + 1) == argb >> 8 & 255 &&
                pixels.getUint8(pixel + 2) == argb & 255;
          });
          check(on).equals("4");

          final TestGesture finger = await t.startGesture(at);
          if (gesture == "hold") {
            await t.pump(const Duration(milliseconds: 600));
          } else if (gesture == "swipe") {
            for (var i = 0; i < 4; i++) {
              await finger.moveBy(const Offset(-20, 0));
            }
          }
          await finger.up();
          await t.pumpAndSettle();
          check(got).deepEquals(["$gesture $on"]);
        });
      }
    }

    testWidgets("one that is new opens with those below it", (t) async {
      await t.pumpWidget(list(["a", "b"]));
      await t.pumpWidget(list(["n", "a", "b"]));
      check(top(t, "a")).equals(20);
      double last = 20;
      for (var i = 0; i < 40; i++) {
        await t.pump(frame);
        final double y = top(t, "a");
        check(y - last)
          ..isGreaterOrEqual(0)
          ..isLessThan(14);
        last = y;
        check(top(t, "b")).isCloseTo(y + height, .001);
        if (y > 20) check(shown(t, "n")).isCloseTo((y - 20) / height, .001);
      }
      check(last).equals(70);
    });

    testWidgets("one that is lifted glides over those that make way", (
      t,
    ) async {
      final ids = ["a", "b", "c", "d", "e"];
      await t.pumpWidget(list(ids));
      final State<StatefulWidget> state = t.state(row("d"));
      await t.pumpWidget(list(["d", "a", "b", "c", "e"]));
      check(places(t, ids))
          .deepEquals({"a": 20, "b": 70, "c": 120, "d": 170, "e": 220});
      final List<Map<String, double>> seen = await follow(t, ids, most: 60);
      check(seen.last)
          .deepEquals({"d": 20, "a": 70, "b": 120, "c": 170, "e": 220});
      // How far each has come, which is one value for all.
      for (final s in seen) {
        final double part = (170 - s["d"]!) / 150;
        for (final (i, id) in ["a", "b", "c"].indexed) {
          check((s[id]! - 20 - i * height) / height).isCloseTo(part, .001);
        }
        check(s["e"]).equals(220);
      }
      check(seen.where((s) => s["d"]! > 20 && s["d"]! < 170).length)
          .isGreaterThan(5);
      check(identical(t.state(row("d")), state)).isTrue();
    });

    testWidgets("one off the screen comes in at the edge", (t) async {
      final List<String> ids = [for (var i = 0; i < 100; i++) "$i"];
      await t.pumpWidget(list(ids));
      check(built.length).isLessThan(20);
      await t.pumpWidget(list(["60", ...ids.where((id) => id != "60")]));
      check(top(t, "60")).equals(600);
      check(top(t, "0")).equals(20);
      await t.pump(frame);
      await t.pump(frame);
      check(top(t, "60"))
        ..isLessThan(600)
        ..isGreaterThan(20);
      await t.pumpAndSettle();
      check(top(t, "60")).equals(20);
      check(top(t, "0")).equals(70);
      check(built.length).isLessThan(20);
    });

    testWidgets("they move together while the list is scrolled", (t) async {
      final List<String> ids = [for (var i = 0; i < 500; i++) "$i"];
      await t.pumpWidget(list(ids));
      scroll.jumpTo(5000);
      await t.pump();
      built.clear();
      // A row on the screen is lifted to the top, far above.
      Map<String, double> before = places(t, ids);
      check(before.length).isGreaterThan(10);
      List<String> next = ["103", ...ids.where((id) => id != "103")];
      await t.pumpWidget(list(next));
      check(places(t, ids)).deepEquals(before);
      List<Map<String, double>> seen = await follow(t, ids);
      check(seen.last["102"]).equals(before["102"]! + height);
      check(seen.last["104"]).equals(before["104"]);
      check(seen.last.containsKey("103")).isFalse();

      // And one from below it.
      before = places(t, ids);
      next = ["300", ...next.where((id) => id != "300")];
      await t.pumpWidget(list(next));
      check(places(t, ids)).deepEquals(before);
      seen = await follow(t, ids);
      check(seen.last["104"]).equals(before["104"]! + height);
      check(
        built.length,
        because: "it builds only what is near",
      ).isLessThan(40);
    });

    testWidgets("a change on the way goes on from what is seen", (t) async {
      final ids = ["a", "b", "c", "d", "e", "n"];
      await t.pumpWidget(list(["a", "b", "c", "d", "e"]));
      await t.pumpWidget(list(["d", "a", "c", "e"]));
      for (var i = 0; i < 5; i++) {
        await t.pump(frame);
      }
      Map<String, double> now = places(t, ids);
      final double open = shown(t, "b");
      check(open)
        ..isGreaterThan(0)
        ..isLessThan(1);
      // The closing one comes back, and another arrives.
      await t.pumpWidget(list(["n", "d", "a", "b", "c", "e"]));
      check(shown(t, "b")).isCloseTo(open, .001);
      final Map<String, double> then = places(t, ids)..remove("n");
      for (final String id in then.keys) {
        check(because: id, then[id]!).isCloseTo(now[id]!, .001);
      }
      await follow(t, ids, most: 40);
      now = places(t, ids);
      check(now).deepEquals({
        for (final (i, id) in ["n", "d", "a", "b", "c", "e"].indexed)
          id: 20 + i * height,
      });
    });

    testWidgets("no change of any kind makes one jump", (t) async {
      final random = math.Random(390);
      final List<String> all = [for (var i = 0; i < 60; i++) "$i"];
      List<String> ids = [...all.take(40)];
      await t.pumpWidget(list(ids));
      for (var round = 0; round < 150; round++) {
        final Map<String, double> before = places(t, all);
        final next = [...ids];
        for (int n = 1 + random.nextInt(3); n > 0; n--) {
          final String id = all[random.nextInt(all.length)];
          final bool gone = next.remove(id) && random.nextInt(3) == 0;
          if (!gone) {
            next.insert(
              random.nextBool() ? 0 : random.nextInt(next.length + 1),
              id,
            );
          }
        }
        ids = next;
        await t.pumpWidget(list(ids));
        final Map<String, double> after = places(t, all);
        for (final MapEntry(key: id, value: y) in before.entries) {
          // Two of a row's kind may be there while it closes in one place.
          if (after[id] case final now?) {
            if (find
                    .byKey(ValueKey(id), skipOffstage: false)
                    .evaluate()
                    .length ==
                1) {
              check(because: "$id, round $round", now).isCloseTo(y, .01);
            }
          }
        }
        for (int i = random.nextInt(30); i > 0; i--) {
          await t.pump(frame);
        }
        if (random.nextInt(4) == 0) {
          scroll.jumpTo(random.nextDouble() * scroll.position.maxScrollExtent);
          await t.pump();
        }
      }
      await t.pumpAndSettle();
      // As in any lazy list, rows that came in above are counted on the way up.
      for (var n = 0; n < 5 && scroll.offset != 0; n++) {
        scroll.jumpTo(0);
        await t.pumpAndSettle();
      }
      check(scroll.offset).equals(0);
      for (final (i, id) in ids.take(8).indexed) {
        check(top(t, id)).isCloseTo(20 + i * height, .01);
      }
    });

    testWidgets("another list, and a catch-up, show at once", (t) async {
      await t.pumpWidget(list(["a", "b"]));
      await t.pumpWidget(list(["c", "a"], scope: "other"));
      check(top(t, "a")).equals(70);
      check(t.hasRunningAnimations).isFalse();
      await t.pumpWidget(list(["1", "2", "3", "4", "c", "a"], scope: "other"));
      check(top(t, "a")).equals(270);
      check(t.hasRunningAnimations).isFalse();
    });

    testWidgets("those scrolled into view are simply there", (t) async {
      await t.pumpWidget(list([for (var i = 0; i < 100; i++) "$i"]));
      scroll.jumpTo(2000);
      await t.pump();
      check(shown(t, "45")).equals(1);
      check(t.hasRunningAnimations).isFalse();
    });

    testWidgets("the last closes before the page says it is empty", (t) async {
      await t.pumpWidget(list(["a"]));
      await t.pumpWidget(list([]));
      await t.pump(frame);
      check(find.text("empty")).findsNothing();
      check(row("a")).findsOne();
      for (var i = 0; i < 24; i++) {
        await t.pump(frame);
      }
      check(key("a")).findsNothing();
      check(
        t
            .widget<Opacity>(
              find.ancestor(
                of: find.text("empty"),
                matching: find.byType(Opacity),
              ),
            )
            .opacity,
      ).isLessThan(1);
      await t.pumpAndSettle();
    });

    testWidgets("they change at once with reduced motion", (t) async {
      await t.pumpWidget(list(["a", "b", "c"], still: true));
      await t.pumpWidget(list(["c", "n", "a"], still: true));
      await t.pump();
      check(places(t, ["a", "b", "c", "n"]))
          .deepEquals({"c": 20, "n": 70, "a": 120});
      check(t.hasRunningAnimations).isFalse();
    });
  });

  String room(MockLoom session, String id) =>
      session.book.contacts.firstWhere((p) => p.id == id).routes.first.roomId;

  void same(Map<String, Object> now, Map<String, Object> then) {
    check(now.keys).unorderedEquals(then.keys);
    for (final MapEntry(:key, :value) in now.entries) {
      final double off = switch ((value, then[key])) {
        (final double a, final double b) => (a - b).abs(),
        (final Offset a, final Offset b) => (a - b).distance,
        _ => double.infinity,
      };
      check(because: key, off).isLessThan(.001);
    }
  }

  group("the inbox", () {
    /// Where [names]' rows are, by their keys, for those on the screen.
    Map<String, double> places(WidgetTester t, Iterable<String> names) => {
      for (final id in names)
        if (key(id).evaluate().isNotEmpty) id: t.getTopLeft(key(id)).dy,
    };

    testWidgets("closes an archived chat, and opens it when it is back", (
      t,
    ) async {
      final session = MockLoom();
      await app(t, session: session, size: const Size(420, 1400));
      final rows = ["lev", "remy", "nora", "ash", "ruth"];
      final Map<String, double> open = places(t, rows);
      check(open.length).equals(5);
      check(open["remy"]!).isLessThan(open["nora"]!);

      await session.setArchived(roomId: room(session, "remy"), on: true);
      await t.pump();
      same(places(t, rows), open);
      await t.pump(frame * 3);
      // What it says stays until it has closed.
      check(find.text("Remy Diaz")).findsOne();
      final double nora = places(t, rows)["nora"]!;
      check(nora)
        ..isLessThan(open["nora"]!)
        ..isGreaterThan(open["remy"]!);
      check(places(t, rows)["ash"]! - nora)
          .isCloseTo(open["ash"]! - open["nora"]!, .001);
      await t.pumpAndSettle();
      check(places(t, rows)["nora"]!).isCloseTo(open["remy"]!, .001);
      check(find.text("Remy Diaz")).findsNothing();

      await session.setArchived(roomId: room(session, "remy"), on: false);
      await t.pump();
      check(places(t, rows)["nora"]!).isCloseTo(open["remy"]!, .001);
      await t.pumpAndSettle();
      same(places(t, rows), open);
    });

    testWidgets("lifts a chat over the others when a message comes", (t) async {
      final session = MockLoom();
      await app(t, session: session, size: const Size(420, 1400));
      final rows = ["lev", "remy", "nora", "ash", "ruth"];
      final Map<String, double> before = places(t, rows);
      await session.sendText(roomId: room(session, "ash"), body: "On my way.");
      await t.pump();
      same(places(t, rows), before);
      await t.pump(frame * 3);
      final Map<String, double> now = places(t, rows);
      final double part =
          (before["ash"]! - now["ash"]!) / (before["ash"]! - before["lev"]!);
      check(part)
        ..isGreaterThan(0)
        ..isLessThan(1);
      final double step = before["remy"]! - before["lev"]!;
      for (final id in ["lev", "remy", "nora"]) {
        check((now[id]! - before[id]!) / step).isCloseTo(part, .001);
      }
      check(now["ruth"]).equals(before["ruth"]);
      await t.pumpAndSettle();
      check(places(t, rows)["ash"]!).isCloseTo(before["lev"]!, .001);
    });

    testWidgets("plays nothing for another tab, view or search", (t) async {
      await app(t);
      void still() {
        for (final Opacity o in t.widgetList<Opacity>(
          find.descendant(
            of: find.byType(MovingRows),
            matching: find.byType(Opacity),
          ),
        )) {
          check(o.opacity).equals(1);
        }
      }

      still();
      await t.tap(find.byTooltip("Search"));
      for (var i = 0; i < 60; i++) {
        await t.pump(frame);
        still();
      }
      for (final query in ["r", "re", "r", ""]) {
        await t.enterText(find.byType(TextField), query);
        await t.pump();
        still();
        await t.pump(frame);
        still();
      }
      await t.pumpAndSettle();
    });

    testWidgets("Active now and the servers move as one", (t) async {
      final session = MockLoom();
      await channels(t, session: session);
      final rows = [
        "active studio",
        "active darkroom",
        "active gear",
        "server Field Notes",
        "server Cutting Room",
      ];
      Map<String, double> last = places(t, rows);
      final Finder servers = find.text("Servers & communities");
      double heading = t.getTopLeft(servers).dy;
      Future<void> follow() async {
        await t.pump();
        for (final MapEntry(:key, :value) in places(t, rows).entries) {
          if (last[key] case final was?) {
            check(because: key, value).isCloseTo(was, .001);
          }
        }
        check(t.getTopLeft(servers).dy).isCloseTo(heading, .001);
        var steps = 0;
        for (var i = 0; i < 40; i++) {
          await t.pump(frame);
          final double now = t.getTopLeft(servers).dy;
          // The first card stays right under its heading.
          if (now != heading) steps++;
          check((now - heading).abs()).isLessThan(25);
          heading = now;
        }
        check(steps).isGreaterThan(5);
        check(t.hasRunningAnimations).isFalse();
        last = places(t, rows);
      }

      await session.markUnread(roomId: room(session, "gear"));
      await follow();
      check(key("active gear")).findsOne();
      await session.setMuted(roomId: room(session, "studio"), on: true);
      await follow();
      check(key("active studio")).findsNothing();

      // A server that gets something unread goes over the others.
      final double under = last["server Cutting Room"]!;
      check(under).isGreaterThan(last["server Field Notes"]!);
      await session.sendText(
        roomId: room(session, "edits"),
        body: "Version four is up.",
      );
      await session.markUnread(roomId: room(session, "edits"));
      await follow();
      check(last["server Cutting Room"]!)
          .isLessThan(last["server Field Notes"]!);
    });
  });

  group("the pins", () {
    /// Two pins past the six that show.
    Future<MockLoom> pinned(WidgetTester t, {bool still = false}) async {
      final session = MockLoom();
      for (final id in ["remy", "lev"]) {
        await session.setFavourite(roomId: room(session, id), on: true);
      }
      await app(t, session: session, still: still, size: const Size(420, 1400));
      return session;
    }

    Finder pin(String name) =>
        find.ancestor(of: find.text(name), matching: find.byType(PinDrag));
    double button(WidgetTester t) => t.getTopLeft(find.byType(TextButton)).dy;
    double first(WidgetTester t) => t.getTopLeft(key("nora")).dy;
    double turned(WidgetTester t) {
      final Transform icon = t.widget(
        find
            .ancestor(
              of: find.byIcon(Symbols.expand_more_rounded),
              matching: find.byType(Transform),
            )
            .first,
      );
      return math
              .atan2(icon.transform.entry(1, 0), icon.transform.entry(0, 0))
              .abs() /
          math.pi;
    }

    testWidgets("come out and go in with all that is below", (t) async {
      await pinned(t);
      check(pin("Remy")).findsNothing();
      final double closed = button(t);
      final double gap = first(t) - closed;
      final double width = t.getSize(find.byType(TextButton)).width;
      await t.tap(find.text("Expand (+2)"));
      final seen = <double>[];
      var wide = width;
      for (var i = 0; i < 40; i++) {
        await t.pump(frame);
        final double at = button(t);
        seen.add(at);
        check(first(t) - at).isCloseTo(gap, .001);
        final double now = t.getSize(find.byType(TextButton)).width;
        check((now - wide).abs()).isLessThan(8);
        wide = now;
        if (at == closed) continue;
        // Its height, its brightness and the icon's turn are one value.
        final double part = t
            .widget<Opacity>(
              find
                  .ancestor(of: pin("Remy"), matching: find.byType(Opacity))
                  .first,
            )
            .opacity;
        check(turned(t)).isCloseTo(part, .001);
        final double all =
            t.getSize(pin("Remy")).height +
            (t.getSize(pin("Remy")).height > 0 ? 4 : 0);
        check(at - closed).isCloseTo(all * part, .001);
      }
      // They are done by now, whatever the button's ink still does.
      await t.pumpAndSettle();
      check(button(t)).equals(seen.last);
      final double open = seen.last;
      check(open - closed).isGreaterThan(90);
      check(seen.where((y) => y > closed && y < open).length).isGreaterThan(5);
      check(find.text("Collapse")).findsOne();
      check(find.textContaining("Expand")).findsNothing();

      await t.tap(find.text("Collapse"));
      await t.pump();
      check(button(t)).isCloseTo(open, .001);
      await t.pump(frame * 3);
      final double part = button(t);
      check(part)
        ..isLessThan(open)
        ..isGreaterThan(closed);
      // Turned round on the way, they go back from there.
      await t.tap(find.byIcon(Symbols.expand_more_rounded));
      await t.pump();
      check(button(t)).isCloseTo(part, .001);
      await t.pumpAndSettle();
      check(button(t)).isCloseTo(open, .001);
      await t.tap(find.text("Collapse"));
      await t.pumpAndSettle();
      check(button(t)).isCloseTo(closed, .001);
      check(pin("Remy")).findsNothing();
    });

    testWidgets("are out and in at once with reduced motion", (t) async {
      await pinned(t, still: true);
      final double closed = button(t);
      await t.tap(find.text("Expand (+2)"));
      await t.pump();
      check(button(t) - closed).isGreaterThan(90);
      check(find.text("Collapse")).findsOne();
    });

    for (final PointerDeviceKind kind in [
      PointerDeviceKind.touch,
      PointerDeviceKind.mouse,
    ]) {
      testWidgets("come out for a drag by ${kind.name}, which goes on", (
        t,
      ) async {
        final MockLoom session = await pinned(t);
        final double closed = button(t);
        final Offset from = t.getCenter(pin("Theo"));
        final TestGesture pointer = await t.createGesture(kind: kind);
        if (kind == PointerDeviceKind.mouse) {
          await pointer.addPointer(location: from);
          await pointer.moveTo(from + const Offset(1, 0));
          await t.pump();
        }
        await pointer.down(from);
        if (kind == PointerDeviceKind.touch) {
          await t.pump(const Duration(milliseconds: 600));
        }
        await pointer.moveBy(const Offset(0, 30));
        await pointer.moveBy(const Offset(0, 10));
        await t.pump();
        check(button(t)).isCloseTo(closed, .001);
        await t.pump(frame * 3);
        final double part = button(t);
        check(part).isGreaterThan(closed);
        await t.pumpAndSettle();
        final double open = button(t);
        check(open).isGreaterThan(part);
        // The pin is still held, and goes where it is let go.
        final Offset to = t.getCenter(pin("Remy"));
        await pointer.moveTo(to);
        await t.pump();
        await pointer.up();
        await t.pump();
        check(button(t)).isCloseTo(open, .001);
        final Finder copies = find.text("Theo");
        check(copies).findsExactly(2);
        for (var i = 0; i < 80; i++) {
          await t.pump(frame);
        }
        check(t.hasRunningAnimations).isFalse();
        check(button(t)).isCloseTo(closed, .001);
        final List<String> order = ProviderScope.containerOf(
          t.element(find.byType(LoomApp)),
        ).read(addressBookProvider(session)).pinIds;
        check((order.indexOf("theo") - order.indexOf("remy")).abs()).equals(1);
        await pointer.removePointer();
      });
    }

    for (final PointerDeviceKind kind in [
      PointerDeviceKind.touch,
      PointerDeviceKind.mouse,
    ]) {
      testWidgets("one let go by ${kind.name} goes to its new cell", (t) async {
        await app(t, size: const Size(420, 1400));
        final Offset from = t.getCenter(pin("Milo"));
        final Offset name = t.getCenter(find.text("Milo")) - from;
        final Offset to = t.getCenter(pin("Iris"));
        final TestGesture pointer = await t.createGesture(kind: kind);
        addTearDown(pointer.removePointer);
        if (kind == PointerDeviceKind.mouse) {
          await pointer.addPointer(location: from);
          await pointer.moveTo(from + const Offset(1, 0));
          await t.pump();
        }
        await pointer.down(from);
        if (kind == PointerDeviceKind.touch) {
          await t.pump(const Duration(milliseconds: 600));
        }
        await pointer.moveBy(const Offset(0, 30));
        await pointer.moveTo(to + const Offset(20, 12));
        await t.pumpAndSettle();
        Offset at = t.getCenter(find.text("Milo").last);
        await pointer.up();
        await t.pump();
        check((t.getCenter(find.text("Milo").last) - at).distance)
            .isLessThan(.01);
        var steps = 0;
        for (var i = 0; i < 80; i++) {
          await t.pump(frame);
          if (find.text("Milo").evaluate().length == 1) break;
          final Offset now = t.getCenter(find.text("Milo").last);
          check((now - at).distance).isLessThan(30);
          if (now != at) steps++;
          at = now;
        }
        check(steps).isGreaterThan(5);
        await t.pumpAndSettle();
        final Offset cell = t.getCenter(pin("Milo"));
        check((cell - to).distance).isLessThan(1);
        check((at - cell - name).distance).isLessThan(2);
      });
    }

    testWidgets("glide to their new cells", (t) async {
      final MockLoom session = await pinned(t);
      final names = ["Inés", "Milo", "Theo", "June", "Iris", "Sage"];
      Map<String, Offset> places() => {
        for (final n in names) n: t.getTopLeft(pin(n)),
      };
      final Map<String, Offset> before = places();
      final AddressBook book = ProviderScope.containerOf(
        t.element(find.byType(LoomApp)),
      ).read(addressBookProvider(session));
      unawaited(book.move("june", 0));
      await t.pump();
      same(places(), before);
      await t.pump(frame * 3);
      final Map<String, Offset> now = places();
      final double part =
          (now["Inés"]!.dx - before["Inés"]!.dx) /
          (before["Milo"]!.dx - before["Inés"]!.dx);
      check(part)
        ..isGreaterThan(0)
        ..isLessThan(1);
      check((now["June"]!.dy - before["June"]!.dy).abs())
          .isCloseTo(part * (before["June"]!.dy - before["Inés"]!.dy), .001);
      check(now["Iris"]).equals(before["Iris"]);
      await t.pumpAndSettle();
      same(places(), {
        "Inés": before["Milo"]!,
        "Milo": before["Theo"]!,
        "Theo": before["June"]!,
        "June": before["Inés"]!,
        "Iris": before["Iris"]!,
        "Sage": before["Sage"]!,
      });
    });

    testWidgets("one that goes meanwhile ends its drag", (t) async {
      final MockLoom session = await pinned(t);
      final double closed = button(t);
      final TestGesture finger = await t.startGesture(t.getCenter(pin("Theo")));
      await t.pump(const Duration(milliseconds: 600));
      await finger.moveBy(const Offset(0, 40));
      await t.pumpAndSettle();
      check(button(t)).isGreaterThan(closed);
      final AddressBook book = ProviderScope.containerOf(
        t.element(find.byType(LoomApp)),
      ).read(addressBookProvider(session));
      unawaited(book.pin("theo", false));
      await t.pumpAndSettle();
      check(button(t)).isCloseTo(closed, .001);
      await finger.up();
      await t.pumpAndSettle();
      check(t.takeException()).isNull();
    });
  });

  group("Search", () {
    double shown(WidgetTester t) => t
        .widget<SliverFadeTransition>(find.byType(SliverFadeTransition).last)
        .opacity
        .value;
    Finder chip(String name) => find.widgetWithText(ChoiceChip, name);
    bool lit(WidgetTester t, String name) =>
        t.widget<ChoiceChip>(chip(name)).selected;
    List<String> rows(WidgetTester t) =>
        t.widget<MovingRows>(find.byType(MovingRows)).ids.toList();

    Future<void> open(WidgetTester t, {bool still = false}) async {
      await app(t, still: still);
      await t.tap(find.byTooltip("Search"));
      await t.pumpAndSettle();
    }

    testWidgets("changes what a chip finds while nothing shows", (t) async {
      await open(t);
      final List<String> all = rows(t);
      final Rect at = t.getRect(chip("All"));
      await t.tap(chip("Bridges"));
      await t.pump();
      check(lit(t, "Bridges")).isTrue();
      check(rows(t)).deepEquals(all);
      double last = 1;
      var hidden = false;
      for (var i = 0; i < 60; i++) {
        await t.pump(frame);
        final double now = shown(t);
        check(because: "frame $i", (now - last).abs()).isLessThan(.25);
        last = now;
        if (rows(t).length != all.length && !hidden) {
          hidden = true;
          check(now).equals(0);
        }
        check(t.getRect(chip("All"))).equals(at);
      }
      check(hidden).isTrue();
      check(last).equals(1);
    });

    testWidgets("ends on the last chip of a quick few, fully shown", (t) async {
      await open(t);
      final List<String> all = rows(t);
      for (final name in ["Bridges", "All", "Bridges"]) {
        await t.tap(chip(name));
        await t.pump(frame);
        await t.pump(frame);
      }
      await t.pumpAndSettle();
      check(rows(t).length).isLessThan(all.length);
      check(shown(t)).equals(1);
      // There and back again before anything changed.
      for (final name in ["All", "Bridges"]) {
        await t.tap(chip(name));
        await t.pump(frame);
      }
      await t.pumpAndSettle();
      check(lit(t, "Bridges")).isTrue();
      check(rows(t).length).isLessThan(all.length);
      check(shown(t)).equals(1);
      // And one more while they come back in.
      await t.tap(chip("All"));
      await t.pump();
      await t.pump(const Duration(milliseconds: 130));
      await t.tap(chip("Bridges"));
      await t.pumpAndSettle();
      check(rows(t).length).isLessThan(all.length);
      check(shown(t)).equals(1);
    });

    testWidgets("does not fade for a letter, and forgets a chip on leaving", (
      t,
    ) async {
      await open(t);
      final List<String> all = rows(t);
      for (final query in ["r", "re"]) {
        await t.enterText(find.byType(TextField), query);
        for (var i = 0; i < 5; i++) {
          await t.pump(frame);
          check(shown(t)).equals(1);
        }
      }
      await t.enterText(find.byType(TextField), "");
      await t.tap(chip("Bridges"));
      await t.pump();
      await t.pump(frame);
      await t.tap(find.byTooltip("Chats"));
      await t.pumpAndSettle();
      check(shown(t)).equals(1);
      await t.tap(find.byTooltip("Search"));
      await t.pumpAndSettle();
      check(lit(t, "All")).isTrue();
      check(rows(t)).deepEquals(all);
    });

    testWidgets("changes at once with reduced motion", (t) async {
      await open(t, still: true);
      final List<String> all = rows(t);
      await t.tap(chip("Bridges"));
      await t.pump();
      check(rows(t).length).isLessThan(all.length);
      check(shown(t)).equals(1);
    });
  });

  group("a server in the strip", () {
    Color fill(WidgetTester t, String strip) =>
        (t
                    .widget<Container>(
                      find.descendant(
                        of: key(strip),
                        matching: find.byWidgetPredicate(
                          (w) =>
                              w is Container &&
                              w.decoration is BoxDecoration &&
                              (w.decoration! as BoxDecoration).border != null,
                        ),
                      ),
                    )
                    .decoration!
                as BoxDecoration)
            .color!;
    Color letters(WidgetTester t) => t
        .widget<Text>(
          find.descendant(
            of: key("strip Field Notes"),
            matching: find.text("FN"),
          ),
        )
        .style!
        .color!;
    Color label(WidgetTester t) => t
        .widget<Text>(
          find.descendant(
            of: key("strip Field Notes"),
            matching: find.text("Field Notes"),
          ),
        )
        .style!
        .color!;
    List<Color> all(WidgetTester t) => [
      fill(t, "strip Field Notes"),
      letters(t),
      label(t),
    ];

    testWidgets("turns its fill, letters and name on one value", (t) async {
      await channels(t);
      final List<Color> from = all(t);
      final List<Rect> places = [
        for (final s in ["strip", "strip Field Notes", "strip Cutting Room"])
          t.getRect(key(s)),
      ];
      await t.tap(key("strip Field Notes"));
      final List<List<Color>> seen = [];
      for (var i = 0; i < 40; i++) {
        await t.pump(frame);
        seen.add(all(t));
        // The bolder name moves neither its tile nor the ones beside it.
        check([
          for (final s in ["strip", "strip Field Notes", "strip Cutting Room"])
            t.getRect(key(s)),
        ]).deepEquals(places);
      }
      await t.pumpAndSettle();
      final List<Color> to = all(t);
      final int half = seen.indexWhere((s) => s[0] != from[0]) + 1;
      for (var i = 0; i < 3; i++) {
        check(from[i]).not((it) => it.equals(to[i]));
        check(seen[half][i])
          ..not((it) => it.equals(from[i]))
          ..not((it) => it.equals(to[i]));
      }
      // They land on one frame.
      check({for (var i = 0; i < 3; i++) seen.indexWhere((s) => s[i] == to[i])})
          .length
          .equals(1);
    });

    testWidgets("turns at once with reduced motion", (t) async {
      await channels(t, still: true);
      await t.tap(key("strip Field Notes"));
      await t.pump();
      final List<Color> now = all(t);
      await t.pump(const Duration(seconds: 1));
      check(all(t)).deepEquals(now);
    });

    testWidgets("changes what is under the strip, which stays put", (t) async {
      await channels(
        t,
        session: MockLoom(
          spaces: const {
            "!remy-chat:example.org": "Garden Club",
            "!nora-chat:example.org": "Print Room",
          },
        ),
      );
      final ScrollPosition strip = t
          .state<ScrollableState>(
            find.descendant(
              of: key("channel servers"),
              matching: find.byType(Scrollable),
            ),
          )
          .position;
      check(strip.maxScrollExtent).isGreaterThan(20);
      strip.jumpTo(20);
      await t.pump();
      double shown() => t
          .widget<SliverFadeTransition>(find.byType(SliverFadeTransition))
          .opacity
          .value;
      final Finder back = find.byTooltip("Back to all channels");
      for (final open in [true, false]) {
        await t.tap(open ? key("strip Field Notes") : back);
        await t.pump();
        double last = 1;
        var turned = false;
        for (var i = 0; i < 60; i++) {
          await t.pump(frame);
          check((shown() - last).abs()).isLessThan(.25);
          last = shown();
          if (back.evaluate().isNotEmpty == open && !turned) {
            turned = true;
            check(last).equals(0);
          }
          check(strip.pixels).equals(20);
        }
        check(turned).isTrue();
        check(last).equals(1);
      }
    });

    testWidgets("does not lag behind a change of theme", (t) async {
      await channels(t);
      await t.tap(key("strip Field Notes"));
      await t.pumpAndSettle();
      t.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(t.platformDispatcher.clearPlatformBrightnessTestValue);
      for (var i = 0; i < 12; i++) {
        await t.pump(const Duration(milliseconds: 16));
        final ColorScheme now = Theme.of(t.element(key("strip Field Notes")))
            .colorScheme;
        check(all(t)).deepEquals([
          now.secondaryContainer,
          now.onSecondaryContainer,
          now.onSurface,
        ]);
      }
    });
  });
}

final _taps = <String>[];

/// A row with a state of its own.
class _Row extends StatefulWidget {
  const new(this.id, {super.key});
  final String id;

  @override
  State<_Row> createState() => _RowState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("id", id));
  }
}

class _RowState extends State<_Row> {
  @override
  Widget build(BuildContext context) => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: () => _taps.add(widget.id),
    child: SizedBox(height: 50, child: Text(widget.id)),
  );
}
