import "dart:math" as math;

import "package:flutter/foundation.dart";
import "package:flutter/rendering.dart";
import "package:flutter/scheduler.dart" show SchedulerBinding;
import "package:material_ui/material_ui.dart";

import "../../../app/theme.dart";
import "../../../components/unfold.dart";

/// More rows than this arriving or changing place at once is a catch-up (a
/// sync after a gap), and shows at once, as it does in a chat.
const _limit = 3;

/// One row's place in the list. The number tells a row from what it left
/// behind, when it went to a place off the screen.
typedef _Key = (String, int);

/// A row, and how much of it is open: on its way from [from] to [to].
@immutable
class _Slot {
  const new(this.key, {this.from = 1, this.to = 1});
  final _Key key;
  final double from;
  final double to;

  String get id => key.$1;
  bool get leaving => to == 0;
  _Slot settled() => _Slot(key, from: to, to: to);
}

/// A list built on demand, like a [SliverList], whose rows never pop (#390).
///
/// One value moves everything a change does. A row that joins opens and one
/// that goes closes, each like an [Unfold], and a row whose place changed
/// glides to it over those it passes, which make way on the same frames. A
/// row from off the screen comes in at the edge.
///
/// Only a change of [ids] while [scope] stays the same moves anything: the
/// first load, another view and a new search show at once, as does every
/// change with reduced motion, and a row scrolled into view is simply there.
class MovingRows extends StatefulWidget {
  const new({
    required this.ids,
    required this.scope,
    required this.row,
    this.padding = EdgeInsets.zero,
    this.empty,
    super.key,
  });

  /// The rows, in order. Each is there once.
  final List<String> ids;

  /// What the list is of. When it changes, the list is another one.
  final Object scope;

  /// Builds one of [ids]. A row that is leaving is not built again, so what
  /// it shows has to last until it has closed.
  final Widget Function(String id) row;
  final EdgeInsets padding;

  /// Fills the page while there are no rows, once the last has closed.
  final Widget? empty;

  @override
  State<MovingRows> createState() => _MovingRowsState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<String>("ids", ids))
      ..add(DiagnosticsProperty<Object>("scope", scope))
      ..add(ObjectFlagProperty<Widget Function(String id)>.has("row", row))
      ..add(DiagnosticsProperty<EdgeInsets>("padding", padding));
  }
}

class _MovingRowsState extends State<MovingRows>
    with SingleTickerProviderStateMixin {
  final GlobalKey _list = GlobalKey();
  late final _at = AnimationController(vsync: this, value: 1);
  late List<_Slot> _slots = [for (final id in widget.ids) _Slot((id, 0))];
  _Move? _move;

  /// The rows as they were last built, for those that are leaving.
  final _rows = <String, Widget>{};

  /// Whether the last row was seen to go.
  bool _emptied = false;

  double _open(_Slot s) => s.from + (s.to - s.from) * _at.value;

  @override
  void didUpdateWidget(MovingRows old) {
    super.didUpdateWidget(old);
    final live = <String, _Slot>{
      for (final _Slot s in _slots)
        if (!s.leaving) s.id: s,
    };
    final same = widget.scope == old.scope;
    if (same && listEquals([...live.keys], widget.ids)) return;
    if (!same || context.motion == Duration.zero || !_change()) {
      _at.value = 1;
      _move = null;
      _emptied = false;
      _slots = [for (final id in widget.ids) _Slot(live[id]?.key ?? (id, 0))];
    }
    final Set<String> kept = {for (final _Slot s in _slots) s.id};
    _rows.removeWhere((id, _) => !kept.contains(id));
  }

  /// Sets the rows off to where [MovingRows.ids] has them now. False if there
  /// is nothing to see, or too much.
  bool _change() {
    final List<String> next = widget.ids;
    final RenderObject? list = _list.currentContext?.findRenderObject();
    // From empty, there are no places to start from; the rows only open.
    final Map<_Key, double> tops = list is _RenderMovingList && list.attached
        ? list.tops()
        : {};

    // Where each row that stays was. One that comes back while it is closing
    // opens again from there.
    final was = <String, _Slot>{};
    for (final leaving in [false, true]) {
      for (final _Slot s in _slots) {
        if (s.leaving == leaving) was.putIfAbsent(s.id, () => s);
      }
    }
    final Map<String, int> to = {for (final (i, id) in next.indexed) id: i};
    final List<_Slot> staying = [
      for (final _Slot s in _slots)
        if (to.containsKey(s.id) && was[s.id] == s) s,
    ];
    final Set<int> still = _longestRun([for (final s in staying) to[s.id]!]);
    final Set<_Key> movers = {
      for (final _Slot s in staying)
        if (!still.contains(to[s.id])) s.key,
    };
    if (next.length - staying.length + movers.length > _limit) return false;

    // The places that are built, in the old list and in the new.
    int first = _slots.indexWhere((s) => tops.containsKey(s.key));
    int last = _slots.lastIndexWhere((s) => tops.containsKey(s.key));
    final bool above = first > 0;
    final bool below = last >= 0 && last < _slots.length - 1;
    final List<int> near = [
      for (final _Slot s in staying)
        if (!movers.contains(s.key) && tops.containsKey(s.key)) to[s.id]!,
    ];
    if (first < 0) first = last = 0;
    bool away(int place) =>
        near.isNotEmpty &&
        (above && place < near.first || below && place > near.last);

    final slots = <_Slot>[
      for (final (i, id) in next.indexed)
        switch (was[id]) {
          null => _Slot((id, 0), from: away(i) ? 1 : 0),
          // It goes where nobody sees it arrive, so it closes where it was.
          final _Slot s when movers.contains(s.key) && away(i) => _Slot((
            id,
            s.key.$2 + 1,
          )),
          final _Slot s => _Slot(s.key, from: _open(s)),
        },
    ];
    final Set<_Key> kept = {for (final _Slot s in slots) s.key};
    // What leaves goes after the row it was after.
    _Key? before;
    for (final (i, s) in _slots.indexed) {
      if (kept.contains(s.key)) {
        if (!movers.contains(s.key)) before = s.key;
      } else if (tops.containsKey(s.key) && _open(s) > 0) {
        final int at = before == null
            ? slots.indexWhere((x) => still.contains(to[x.id]))
            : slots.indexWhere((x) => x.key == before) + 1;
        slots.insert(math.max(at, 0), _Slot(s.key, from: _open(s), to: 0));
        before = s.key;
      }
      // One that was not built comes in from past the edge it was behind.
      if (movers.contains(s.key) && !tops.containsKey(s.key)) {
        tops[s.key] = i < first ? double.negativeInfinity : double.infinity;
      }
    }

    final move = _Move(tops, movers.intersection(kept), _at);
    // The page may lay out more than once before this change is first seen.
    SchedulerBinding.instance.addPostFrameCallback((_) => move.seen = true);
    _slots = slots;
    _move = move;
    _at.value = 0;
    _at
        .animateTo(
          1,
          duration: context.motion,
          curve: move.movers.isEmpty ? Unfold.curve : swift,
        )
        .whenCompleteOrCancel(() {
          if (mounted && _move == move && _at.isCompleted) _settle();
        });
    return true;
  }

  void _settle() {
    final RenderObject? list = _list.currentContext?.findRenderObject();
    final Map<_Key, double> tops = list is _RenderMovingList
        ? list.tops()
        : const {};
    // A closed row that has been scrolled away stays until the next change:
    // the list counts from the rows it has, and would jump by one.
    final bool drop = _slots.every(
      (s) => !s.leaving || tops.containsKey(s.key),
    );
    setState(() {
      _move = null;
      _slots = [
        for (final _Slot s in _slots)
          if (!s.leaving || !drop) s.settled(),
      ];
      _emptied = _slots.isEmpty;
    });
  }

  @override
  void dispose() {
    _at.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<_Slot> slots = _slots;
    if (slots.isEmpty) {
      final Widget? empty = widget.empty;
      if (empty == null) return const SliverToBoxAdapter();
      return SliverFillRemaining(
        hasScrollBody: false,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: _emptied ? 0 : 1, end: 1),
          duration: context.motion,
          curve: Unfold.curve,
          builder: (_, shown, page) => Opacity(opacity: shown, child: page),
          child: empty,
        ),
      );
    }
    Map<_Key, int>? places;
    return SliverPadding(
      padding: widget.padding,
      sliver: _MovingList(
        key: _list,
        keys: [for (final _Slot s in slots) s.key],
        leaving: {
          for (final _Slot s in slots)
            if (s.leaving) s.key,
        },
        move: _move,
        fill: Theme.of(context).scaffoldBackgroundColor,
        delegate: SliverChildBuilderDelegate(
          childCount: slots.length,
          findChildIndexCallback: (key) => key is ValueKey<_Key>
              ? (places ??= {
                  for (final (i, s) in slots.indexed) s.key: i,
                })[key.value]
              : null,
          (_, i) {
            final _Slot s = slots[i];
            final Widget row = s.leaving
                ? _rows[s.id] ?? const SizedBox.shrink()
                : _rows[s.id] = widget.row(s.id);
            // The same widgets at rest, so the row keeps its state. One that
            // is leaving only shows: its chat has already gone elsewhere. It
            // still takes a tap, or that would open the row it shows over.
            return AbsorbPointer(
              key: ValueKey(s.key),
              absorbing: s.leaving,
              child: ExcludeFocus(
                excluding: s.leaving,
                child: ExcludeSemantics(
                  excluding: s.leaving,
                  child: HeroMode(
                    enabled: !s.leaving,
                    child: UnfoldTransition(
                      open: s.from == s.to
                          ? AlwaysStoppedAnimation(s.to)
                          : _at.drive(Tween(begin: s.from, end: s.to)),
                      child: SizedBox(width: double.infinity, child: row),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

/// The values of the longest rising run in [places], skipping what is out of
/// order: the rows that kept their order. The others are what moved.
Set<int> _longestRun(List<int> places) {
  // The place each run of a length ends on, lowest first, and what each place
  // followed.
  final ends = <int>[];
  final after = <int, int?>{};
  for (final p in places) {
    var low = 0;
    int high = ends.length;
    while (low < high) {
      final int mid = (low + high) ~/ 2;
      ends[mid] < p ? low = mid + 1 : high = mid;
    }
    after[p] = low == 0 ? null : ends[low - 1];
    low == ends.length ? ends.add(p) : ends[low] = p;
  }
  final run = <int>{};
  for (int? p = ends.lastOrNull; p != null; p = after[p]) {
    run.add(p);
  }
  return run;
}

/// One change of a list, on its way from 0 to 1 with [at].
class _Move {
  new(this.tops, this.movers, this.at);

  /// Where the rows that were built showed when it began. Past every other
  /// for one that comes in from past an edge.
  final Map<_Key, double> tops;

  /// Those that change places. The others only make way.
  final Set<_Key> movers;
  final Animation<double> at;

  /// Whether a frame of it has been drawn, after which where each row started
  /// from is settled.
  bool seen = false;
}

class _MovingList extends SliverList {
  const new({
    required this.keys,
    required this.leaving,
    required this.move,
    required this.fill,
    required super.delegate,
    super.key,
  });
  final List<_Key> keys;
  final Set<_Key> leaving;
  final _Move? move;
  final Color fill;

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderMovingList(
        childManager: context as SliverMultiBoxAdaptorElement,
        keys: keys,
        leaving: leaving,
        change: move,
        fill: fill,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMovingList renderObject,
  ) => renderObject
    ..keys = keys
    ..leaving = leaving
    ..change = move
    ..fill = fill;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<_Key>("keys", keys))
      ..add(IterableProperty<_Key>("leaving", leaving))
      ..add(DiagnosticsProperty<_Move?>("move", move))
      ..add(ColorProperty("fill", fill));
  }
}

/// A [RenderSliverList] that draws each row between where it was and where it
/// is. Everything asks [childMainAxisPosition] for that, so taps and screen
/// readers find a row where it is seen.
class _RenderMovingList extends RenderSliverList {
  new({
    required super.childManager,
    required this.keys,
    required this.leaving,
    required this.fill,
    _Move? change,
  }) {
    this.change = change;
  }

  List<_Key> keys;

  /// Those of [keys] that are on their way out.
  Set<_Key> leaving;

  /// What a row on the move hides the rows it passes with: the page's colour.
  Color fill;

  _Move? get change => _move;
  _Move? _move;
  set change(_Move? value) {
    if (value == _move) return;
    if (attached) {
      _move?.at.removeListener(_tick);
      value?.at.addListener(_tick);
    }
    _move = value;
    _from.clear();
    markNeedsLayout();
  }

  /// How far from its place each row starts.
  final _from = <_Key, double>{};

  void _tick() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _move?.at.addListener(_tick);
  }

  @override
  void detach() {
    _move?.at.removeListener(_tick);
    super.detach();
  }

  Iterable<RenderBox> get _children sync* {
    for (RenderBox? c = firstChild; c != null; c = childAfter(c)) {
      yield c;
    }
  }

  _Key? _key(RenderBox child) => keys.elementAtOrNull(indexOf(child));

  /// Where the rows that are built show now.
  Map<_Key, double> tops() => geometry == null
      ? {}
      : {
          for (final RenderBox c in _children)
            if (_key(c) case final key?)
              if (childScrollOffset(c) != null) key: childMainAxisPosition(c),
        };

  @override
  void performLayout() {
    super.performLayout();
    final _Move? move = _move;
    final SliverGeometry now = geometry!;
    if (move == null || now.scrollOffsetCorrection != null) return;
    if (!move.seen) {
      _from.clear();
      for (final RenderBox c in _children) {
        final _Key? key = _key(c);
        final double? top = move.tops[key];
        if (key == null || top == null) continue;
        final double start = switch (top) {
          double.negativeInfinity => -paintExtentOf(c),
          double.infinity => constraints.remainingPaintExtent,
          _ => top,
        };
        _from[key] = start - super.childMainAxisPosition(c);
      }
    }
    // A row may start past the end of the list, or go over it.
    geometry = now.copyWith(hasVisualOverflow: true);
  }

  /// How far from its place the row at [index] starts. One that was not there
  /// goes with its neighbours, which make way for it.
  double _start(int index) {
    final _Move? move = _move;
    if (move == null || _from.isEmpty || index >= keys.length) return 0;
    if (_from[keys[index]] case final double known) return known;
    for (final Iterable<_Key> side in [
      keys.take(index).toList().reversed,
      keys.skip(index + 1),
    ]) {
      for (final key in side) {
        if (move.movers.contains(key)) continue;
        if (_from[key] case final double near) return _from[keys[index]] = near;
      }
    }
    return 0;
  }

  @override
  double childMainAxisPosition(RenderBox child) {
    final double place = super.childMainAxisPosition(child);
    final _Move? move = _move;
    return move == null
        ? place
        : place + _start(indexOf(child)) * (1 - move.at.value);
  }

  /// How high a row lies over the others while it is on the move. One that
  /// goes can have been changing places until then, and still be over rows
  /// that stay.
  int _level(RenderBox child) {
    final _Key? key = _key(child);
    if (_move?.movers.contains(key) ?? false) return 2;
    return leaving.contains(key) ? 1 : 0;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final Set<_Key> movers = _move?.movers ?? const {};
    if (movers.isEmpty && leaving.isEmpty ||
        constraints.axisDirection != AxisDirection.down) {
      return super.paint(context, offset);
    }
    // The rows that move go over those that make way, and hide them: two
    // chats' words are never on top of one another.
    for (var level = 0; level <= 2; level++) {
      for (final RenderBox c in _children) {
        if (_level(c) != level) continue;
        final double top = childMainAxisPosition(c);
        if (top >= constraints.remainingPaintExtent ||
            top + paintExtentOf(c) <= 0) {
          continue;
        }
        final Offset at = offset + Offset(childCrossAxisPosition(c), top);
        if (level > 0) {
          context.canvas.drawRRect(
            RRect.fromRectAndRadius(at & c.size, const Radius.circular(16)),
            Paint()..color = fill,
          );
        }
        context.paintChild(c, at);
      }
    }
  }

  @override
  bool hitTestChildren(
    SliverHitTestResult result, {
    required double mainAxisPosition,
    required double crossAxisPosition,
  }) {
    // The reverse of [paint]: the row seen on top is the one that is touched.
    for (var level = 2; level > 0; level--) {
      for (RenderBox? c = lastChild; c != null; c = childBefore(c)) {
        if (_level(c) == level &&
            hitTestBoxChild(
              BoxHitTestResult.wrap(result),
              c,
              mainAxisPosition: mainAxisPosition,
              crossAxisPosition: crossAxisPosition,
            )) {
          return true;
        }
      }
    }
    return super.hitTestChildren(
      result,
      mainAxisPosition: mainAxisPosition,
      crossAxisPosition: crossAxisPosition,
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IterableProperty<_Key>("keys", keys))
      ..add(IterableProperty<_Key>("leaving", leaving))
      ..add(DiagnosticsProperty<_Move?>("change", change))
      ..add(ColorProperty("fill", fill));
  }
}
