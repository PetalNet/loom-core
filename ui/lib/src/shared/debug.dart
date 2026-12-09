/// `?debug=1` turns on diagnostic logging in release builds, such as the
/// rooms whose preview is still loading, so a tester can copy it from the
/// browser console.
final bool verbose = Uri.base.queryParameters["debug"] == "1";

/// Prints `message` when [verbose] is on.
void trace(String message) {
  // The deliberate opt-in console channel for testers.
  // ignore: avoid_print
  if (verbose) print("[loom] $message");
}
