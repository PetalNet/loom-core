import "dart:async";

import "package:flutter/gestures.dart";
import "package:flutter/rendering.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "providers.dart";
import "style.dart";

const _own = #ownPinch;

/// Marks a widget that zooms itself, such as an [InteractiveViewer], so a
/// touch pinch on it is not also an app zoom. A trackpad pinch needs no
/// mark: the deepest handler claims the scale signal.
Widget ownPinch(Widget child) => MetaData(
  metaData: _own,
  behavior: HitTestBehavior.translucent,
  child: child,
);

/// Pinch zoom on the web (#112). Flutter web turns a trackpad pinch
/// (ctrl+wheel) into a scale signal and keeps the browser from zooming, and
/// its page sets touch-action: none, so the browser never zooms. Here a
/// pinch scales the whole app instead, laid out like the browser's own zoom
/// and kept for the next visit. Other platforms pass [child] through.
class PinchZoom extends HookConsumerWidget {
  const new({required this.child, this.enabled = kIsWeb, super.key});

  final Widget child;
  final bool enabled;

  static const prefKey = "ui.zoom";
  static const min = 0.5;
  static const max = 3.0;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    if (!enabled) return child;
    final prefs = ref.watch(deviceSettingsProvider);
    final zoom = useState(prefs?.getDouble(prefKey) ?? 1.0);
    final touches = useRef(<int, Offset>{});
    final pinch = useRef<({double span, double zoom})?>(null);
    void set(double z) {
      // Close to 100% snaps back, so the original size is easy to find.
      final next = (z - 1).abs() < .04 ? 1.0 : z.clamp(min, max);
      if (next == zoom.value) return;
      zoom.value = next;
      unawaited(prefs?.setDouble(prefKey, next));
    }

    double span() {
      final [a, b, ...] = touches.value.values.toList();
      return (a - b).distance;
    }

    void lift(PointerEvent e) {
      touches.value.remove(e.pointer);
      pinch.value = null;
    }

    final z = zoom.value;
    final mq = MediaQuery.of(c);
    return Listener(
      onPointerSignal: (e) {
        if (e is! PointerScaleEvent) return;
        GestureBinding.instance.pointerSignalResolver.register(
          e,
          (e) => set(zoom.value * (e as PointerScaleEvent).scale),
        );
      },
      onPointerDown: (e) {
        if (e.kind != PointerDeviceKind.touch) return;
        final hit = HitTestResult();
        WidgetsBinding.instance.hitTestInView(hit, e.position, e.viewId);
        final owned = hit.path.any(
          (h) =>
              h.target is RenderMetaData &&
              (h.target as RenderMetaData).metaData == _own,
        );
        if (owned) return;
        touches.value[e.pointer] = e.position;
        pinch.value = touches.value.length == 2
            ? (span: span(), zoom: zoom.value)
            : null;
      },
      onPointerMove: (e) {
        if (!touches.value.containsKey(e.pointer)) return;
        touches.value[e.pointer] = e.position;
        final start = pinch.value;
        if (start != null && start.span > 0) {
          set(start.zoom * span() / start.span);
        }
      },
      onPointerUp: lift,
      onPointerCancel: lift,
      // The child always sits under the same widgets, so zooming never
      // rebuilds the app's state.
      child: LayoutBuilder(
        builder: (c, box) {
          final size = box.biggest / z;
          return FittedBox(
            fit: BoxFit.fill,
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: size,
              child: MediaQuery(
                data: mq.copyWith(
                  size: size,
                  devicePixelRatio: mq.devicePixelRatio * z,
                  padding: mq.padding / z,
                  viewPadding: mq.viewPadding / z,
                  viewInsets: mq.viewInsets / z,
                  systemGestureInsets: mq.systemGestureInsets / z,
                ),
                child: child,
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(DiagnosticsProperty<bool>("enabled", enabled));
  }
}
