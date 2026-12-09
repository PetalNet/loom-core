import "dart:async";

import "package:riverpod_annotation/riverpod_annotation.dart";

part "clock.g.dart";

/// How often a relative time label has to change. Labels share these
/// wall-clock-aligned ticks, so every "5s", "3m" or "Yesterday" on screen
/// changes at the same moment.
enum Tick {
  second(Duration(seconds: 1)),
  fiveSeconds(Duration(seconds: 5)),
  minute(Duration(minutes: 1)),

  /// Local midnight: "Yesterday", weekdays and dates only change then.
  day(null);

  new(this.period);
  final Duration? period;
}

/// The current time, refreshed on [tick]'s next boundary. Auto-dispose and
/// Riverpod pausing hidden consumers stop the timer for labels off screen.
@riverpod
DateTime now(Ref ref, Tick tick) {
  final now = DateTime.now();
  final DateTime next;
  if (tick.period case final p?) {
    final us = p.inMicroseconds;
    next = DateTime.fromMicrosecondsSinceEpoch(
      (now.microsecondsSinceEpoch ~/ us + 1) * us,
    );
  } else {
    next = DateTime(now.year, now.month, now.day + 1);
  }
  final timer = Timer(next.difference(now), ref.invalidateSelf);
  ref.onDispose(timer.cancel);
  return now;
}
