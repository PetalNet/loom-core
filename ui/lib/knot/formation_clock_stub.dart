/// Milliseconds since the epoch at which the formation timeline began. Off
/// the web there is no page splash, so it begins now.
double formationEpochStart() => DateTime.now().microsecondsSinceEpoch / 1000;

/// Off the web there is no page splash.
bool pageSplashUp() => false;

void pageSplashStatus(String status) {}

void pageSplashDone() {}
