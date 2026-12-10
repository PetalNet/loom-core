import "package:fast_immutable_collections/fast_immutable_collections.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";

import "../../../../loom.dart";

part "timeline_view.g.dart";

/// A timeline row: its room and item ID.
typedef RowKey = (String roomId, String id);

/// What the timeline shows besides the snapshot: the bubble whose time is
/// open, the one flashing after a jump, and those hidden here at once (the
/// core drops them from later snapshots).
typedef TimelineViewState = ({
  RowKey? expanded,
  RowKey? flash,
  ISet<RowKey> hidden,
});

@riverpod
class TimelineView extends _$TimelineView {
  @override
  TimelineViewState build(LoomSession session, String personId) =>
      (expanded: null, flash: null, hidden: const ISetConst({}));

  /// Shows or hides [key]'s time.
  void toggle(RowKey key) => state = (
    expanded: state.expanded == key ? null : key,
    flash: state.flash,
    hidden: state.hidden,
  );

  void flash(RowKey? key) => state = (
    expanded: state.expanded,
    flash: key,
    hidden: state.hidden,
  );

  void hide(RowKey key, {bool hidden = true}) => state = (
    expanded: state.expanded,
    flash: state.flash,
    hidden: hidden ? state.hidden.add(key) : state.hidden.remove(key),
  );
}
