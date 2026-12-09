import "dart:js_interop";

import "package:web/web.dart" as web;

/// Logs [report] as one `console.error`, so the browser shows the whole
/// report as one entry a tester can copy.
void consoleError(String report) => web.console.error(report.toJS);
