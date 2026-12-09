import "dart:async";

import "package:flutter/foundation.dart";
import "package:flutter/gestures.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:material_ui/material_ui.dart";

import "../../../shared/browser_menu.dart";

/// The message text the mouse pressed last.
FocusNode? _last;

/// A message's text, which a mouse selects as on a web page: drag, double-
/// and triple-click, Shift+click, Ctrl+C and Ctrl+A within the one message,
/// and the browser's own menu with Copy on a right-click on the selection
/// (Eli 12-08: "adhere to the platform behavior"). Elsewhere a click still
/// shows the time and a right-click opens the message menu. Phones keep
/// long-press for the message menu, whose Select text is their way in
/// (Parker 12-03).
class MessageText extends HookWidget {
  const new({
    required this.onTap,
    required this.onMenu,
    required this.child,
    super.key,
  });

  /// A click that selected nothing.
  final VoidCallback onTap;

  /// A right-click with nothing selected here.
  final VoidCallback onMenu;
  final Widget child;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(ObjectFlagProperty<VoidCallback>.has("onTap", onTap))
      ..add(ObjectFlagProperty<VoidCallback>.has("onMenu", onMenu));
  }

  @override
  Widget build(BuildContext c) {
    if (defaultTargetPlatform
        case TargetPlatform.android || TargetPlatform.iOS) {
      return child;
    }
    final focus = useFocusNode();
    final selected = useRef(false);
    final click = useRef<Timer?>(null);
    final press = useRef<Offset?>(null);
    useEffect(
      () =>
          () => click.value?.cancel(),
      const [],
    );
    return Listener(
      onPointerDown: (p) {
        if (p.kind != PointerDeviceKind.mouse) return;
        click.value?.cancel();
        // Every message's selection area taps as one group, so a click in
        // another message isn't "outside" the last one: clear that here,
        // as a page clears its selection on any click.
        if (_last != focus) _last?.unfocus();
        _last = focus;
        press.value = p.buttons == kPrimaryMouseButton ? p.position : null;
        if (p.buttons == kSecondaryMouseButton && !selected.value) {
          skipBrowserMenu();
          // Off the selection, so the browser can't select a word under it.
          focus.unfocus();
          onMenu();
        }
      },
      // A drag selects instead of clicking.
      onPointerMove: (p) {
        if (press.value case final at?
            when (p.position - at).distance > kTouchSlop) {
          press.value = null;
        }
      },
      onPointerUp: (p) {
        if (press.value == null) return;
        press.value = null;
        // Wait out a double-click; by then a click on text has selected
        // nothing and a second or third click has selected a word or line.
        click.value = Timer(kDoubleTapTimeout, () {
          if (!selected.value) onTap();
        });
      },
      child: SelectionArea(
        focusNode: focus,
        onSelectionChanged: (s) =>
            selected.value = s?.plainText.isNotEmpty ?? false,
        child: child,
      ),
    );
  }
}
