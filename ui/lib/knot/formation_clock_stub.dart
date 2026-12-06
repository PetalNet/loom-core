/// Milliseconds since the epoch at which the formation timeline began. Off
/// the web there is no page to hand over from, so it begins now.
double formationEpochStart() => DateTime.now().microsecondsSinceEpoch / 1000;

/// Off the web there is no page video to hand over from.
void formationLive() {}
