/// "granted", "denied" or "default"; null where the platform has none.
String? notifyPermission() => null;

/// Asks the browser; call only from a user's tap. Returns the new state.
Future<String?> requestNotifyPermission() async => null;

/// The tab is hidden or another window has focus.
bool get tabInBackground => false;

void showNotice({
  required String title,
  required String body,
  required String tag,
  required void Function() onClick,
}) {}
