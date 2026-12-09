/// Prints [report] in one piece.
void consoleError(String report) {
  // The deliberate channel for crash reports in release builds.
  // ignore: avoid_print
  print(report);
}
