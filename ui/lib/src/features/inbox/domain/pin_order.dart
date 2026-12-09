import "dart:collection";
import "dart:math" as math;

import "../../../../style.dart";
import "../../session/domain/session.dart";

/// Pinned rows in the order Beeper stores: each row's lowest `m.favourite`
/// tag `order` among its rooms, ascending; rows without one keep their
/// place after the ordered ones (the sort is stable).
List<ThreadRow> byPinOrder(
  List<ThreadRow> pins,
  Map<String, RoomSummary> rooms,
) {
  double at(ThreadRow r) => r.contact.routes
      .map((route) => rooms[route.roomId]?.pinOrder)
      .nonNulls
      .fold(double.infinity, math.min);
  final keyed = [for (final (i, r) in pins.indexed) (at(r), i, r)]
    ..sort((a, b) {
      final c = a.$1.compareTo(b.$1);
      return c != 0 ? c : a.$2 - b.$2;
    });
  return [for (final (_, _, r) in keyed) r];
}
