import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:intl/intl.dart";

import "providers.dart";
import "style.dart";

/// A relative time label and the shared tick it must refresh on, or null once
/// it is an absolute date that never changes again.
///
/// - under 30 s: "5s", every second; under a minute: every 5 s ("35s")
/// - under an hour: "3m", every minute
/// - today: the clock time; yesterday: "Yesterday"; under a week: the weekday;
///   all refreshed at local midnight
/// - a week or more: the date, with the year only when it is not this year
(String, Tick?) ago(DateTime t, DateTime now, [String? locale]) {
  final age = now.difference(t);
  if (age < Duration.zero) return (DateFormat.jm(locale).format(t), Tick.day);
  if (age.inSeconds < 30) return ("${age.inSeconds}s", Tick.second);
  if (age.inSeconds < 60) {
    return ("${age.inSeconds ~/ 5 * 5}s", Tick.fiveSeconds);
  }
  if (age.inMinutes < 60) return ("${age.inMinutes}m", Tick.minute);
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  return switch (days) {
    0 => (DateFormat.jm(locale).format(t), Tick.day),
    1 => ("Yesterday", Tick.day),
    < 7 => (DateFormat.E(locale).format(t), Tick.day),
    _ when t.year == now.year => (DateFormat.MMMd(locale).format(t), null),
    _ => (DateFormat.yMMMd(locale).format(t), null),
  };
}

/// [ago] for [time], refreshed with every other label in the same bucket.
/// Labels off screen are disposed or paused, which stops their ticks.
class Ago extends ConsumerWidget {
  const new(this.time, {this.style, this.prefix = "", super.key});
  final DateTime time;
  final TextStyle? style;

  /// Text before the label, such as "Active on Matrix · ".
  final String prefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (time.millisecondsSinceEpoch == 0) return const SizedBox.shrink();
    final (_, tick) = ago(time, DateTime.now());
    final now = tick == null ? DateTime.now() : ref.watch(nowProvider(tick));
    return Text("$prefix${ago(time, now).$1}", style: style);
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<DateTime>("time", time))
      ..add(DiagnosticsProperty<TextStyle?>("style", style))
      ..add(StringProperty("prefix", prefix));
  }
}
