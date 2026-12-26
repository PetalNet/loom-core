import "dart:async";

import "package:flutter/foundation.dart";
import "package:flutter/semantics.dart";
import "package:material_ui/material_ui.dart";

/// Has a screen reader say [text], which nothing on show does. Where the
/// system takes no announcements, a live region over every page holds it for
/// as long as it takes to be read out.
void say(BuildContext context, String text) {
  final TextDirection direction = Directionality.of(context);
  if (MediaQuery.supportsAnnounceOf(context)) {
    unawaited(
      SemanticsService.sendAnnouncement(View.of(context), text, direction),
    );
    return;
  }
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => Align(
      alignment: Alignment.topLeft,
      child: _Said(text, direction: direction, onDone: () => entry.remove()),
    ),
  );
  Overlay.maybeOf(context, rootOverlay: true)?.insert(entry);
}

class _Said extends StatefulWidget {
  const new(this.text, {required this.direction, required this.onDone});
  final String text;
  final TextDirection direction;
  final VoidCallback onDone;

  @override
  State<_Said> createState() => _SaidState();

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("text", text))
      ..add(EnumProperty<TextDirection>("direction", direction))
      ..add(ObjectFlagProperty<VoidCallback>.has("onDone", onDone));
  }
}

class _SaidState extends State<_Said> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 5), widget.onDone);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Semantics(
      container: true,
      liveRegion: true,
      label: widget.text,
      textDirection: widget.direction,
      // A region of no size is not there for a screen reader.
      child: const SizedBox.square(dimension: 1),
    ),
  );
}
