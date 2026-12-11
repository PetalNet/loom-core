// Pieces inside and under a conversation bubble: media, the quoted reply and
// the delivery line from the locked message-states mock (msgstates2).
import "dart:async";
import "dart:math" as math;

import "package:flutter/gestures.dart";
import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";

import "body_text.dart";
import "providers.dart";
import "style.dart";

/// An image or video poster from the timeline, downloaded (and decrypted) by
/// the core. Files and audio get a plain row with the file name.
class MediaView extends HookConsumerWidget {
  const new({
    required this.session,
    required this.media,
    this.onOpen,
    this.onTap,
    this.radius = 12,
    super.key,
  });
  final LoomSession session;
  final MediaInfo media;

  /// 20 for a tile standing alone in the timeline.
  final double radius;

  /// Opens the lightbox, or for a file saves it; without it a tap on a photo
  /// opens a plain full-size view.
  final VoidCallback? onOpen;

  /// Called on every tap of the tile before it opens, such as to show its
  /// time under it.
  final VoidCallback? onTap;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onOpen", onOpen))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap))
      ..add(DoubleProperty("radius", radius));
  }

  bool get _visual =>
      (media.mimetype ?? "").startsWith("image/") || media.thumbnail != null;

  /// Images and video posters stand alone as rounded tiles, not in bubbles.
  static bool isTile(MediaInfo m) =>
      (m.mimetype ?? "").startsWith("image/") ||
      (m.mimetype ?? "").startsWith("video/") ||
      m.thumbnail != null;

  /// The tile's size from the sender's info.w/h: at most 72% of the width
  /// and 360 dp tall, keeping the aspect so nothing is cropped and the
  /// placeholder already has the final size.
  static Size tileSize(BuildContext c, MediaInfo m) {
    final maxW = math.min<double>(360, MediaQuery.sizeOf(c).width * .72);
    final aspect = switch ((m.width, m.height)) {
      (final w?, final h?) when w > 0 && h > 0 => (w / h).clamp(.5, 4.0),
      _ => 4 / 3,
    };
    var w = maxW;
    var h = w / aspect;
    if (h > 360) {
      h = 360;
      w = h * aspect;
    }
    return Size(w, h);
  }

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final size = tileSize(c, media);
    // A photo that arrives while its chat is open can fail its first
    // download; retry after 2, 4 and 8 s, then on a tap, instead of
    // keeping the broken tile until the chat is reopened.
    final attempt = useState(0);
    final photo = mediaBytesProvider(
      session,
      media.thumbnail ?? media.source,
      width: media.thumbnail == null ? 800 : null,
      height: media.thumbnail == null ? 800 : null,
    );
    final data = _visual ? ref.watch(photo) : null;
    void retry() {
      attempt.value++;
      ref.invalidate(photo);
    }

    // Not while a retry is loading: it keeps the error it replaces.
    final failed = data != null && data.hasError && !data.isLoading;
    useEffect(() {
      if (!failed) return null;
      debugPrint("Media download failed (try ${attempt.value + 1}): ${data.error}");
      if (attempt.value >= 3) return null;
      final timer = Timer(Duration(seconds: 2 << attempt.value), retry);
      return timer.cancel;
      // Runs when a load fails, not on every new AsyncValue; retry is a new
      // closure every build.
      // ignore_keys: data, retry
    }, [failed, attempt.value]);
    if (!isTile(media)) {
      return Semantics(
        button: onOpen != null,
        child: MouseRegion(
          cursor: onOpen == null ? MouseCursor.defer : SystemMouseCursors.click,
          child: GestureDetector(
            onTap: onOpen,
            behavior: HitTestBehavior.opaque,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Symbols.description_rounded, size: 20),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(media.filename, overflow: TextOverflow.ellipsis),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final tile = SizedBox(
      width: size.width,
      child: AspectRatio(
        aspectRatio: size.aspectRatio,
        child: switch (data) {
          _ when !_visual => GestureDetector(
            onTap: () {
              onTap?.call();
              onOpen?.call();
            },
            child: const ColoredBox(
              color: Colors.black,
              child: Center(
                child: Icon(
                  Symbols.play_arrow_rounded,
                  color: Colors.white,
                  size: 44,
                ),
              ),
            ),
          ),
          AsyncData(value: final data) => GestureDetector(
            onTap: () {
              onTap?.call();
              (onOpen ?? () => _open(c))();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image.memory(data, fit: BoxFit.contain),
                // Videos show their poster with a play mark.
                if ((media.mimetype ?? "").startsWith("video/"))
                  Center(
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: const BoxDecoration(
                        color: Color(0x99000000),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Symbols.play_arrow_rounded,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          _ when failed => GestureDetector(
            onTap: retry,
            child: ColoredBox(
              color: Theme.of(c).colorScheme.surfaceContainerHigh,
              child: const Center(child: Icon(Symbols.broken_image_rounded)),
            ),
          ),
          // A tonal block at the final size: no layout jump when it loads.
          _ => ColoredBox(color: Theme.of(c).colorScheme.surfaceContainerHigh),
        },
      ),
    );
    // A hairline on the tile's own shape, so a near-black photo in dark mode
    // or a near-white one in light still reads as a photo (Eli 12-08), while
    // photos stay rounded media, not bubble wrapped (Parker 12-04).
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(c).colorScheme.outlineVariant),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: tile,
      ),
    );
  }

  /// Full-size view: the original file, not the thumbnail.
  void _open(BuildContext c) => Navigator.of(c).push(
    MaterialPageRoute<void>(
      builder: (c) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Text(media.filename, overflow: TextOverflow.ellipsis),
        ),
        body: Center(
          child: FutureBuilder(
            future: session.mediaBytes(source: media.source),
            builder: (c, s) => s.hasData
                ? InteractiveViewer(
                    maxScale: 5,
                    child: Image.memory(Uint8List.fromList(s.requireData)),
                  )
                : s.hasError
                ? const Text(
                    "Could not load this photo.",
                    style: TextStyle(color: Colors.white),
                  )
                : const CircularProgressIndicator(),
          ),
        ),
      ),
    ),
  );
}

/// The original's photo or video poster in a reply: a rounded square
/// thumbnail, or [fallback] while it loads, if it cannot, or for a file.
class QuoteThumb extends HookConsumerWidget {
  const new({
    required this.session,
    required this.media,
    this.size = 40,
    this.fallback = const SizedBox.shrink(),
    super.key,
  });
  final LoomSession session;
  final MediaInfo media;
  final double size;
  final Widget fallback;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(DoubleProperty("size", size));
  }

  /// What the quote says instead of the original's text: its caption, else
  /// what it is, else (a file with a thumbnail) its name.
  static String label(MediaInfo m) => switch (m.caption?.trim()) {
    final c? when c.isNotEmpty => c,
    _ when (m.mimetype ?? "").startsWith("video/") || m.durationMs != null =>
      "Video",
    _ when (m.mimetype ?? "").startsWith("image/") => "Photo",
    _ => m.filename,
  };

  static bool shows(MediaInfo m) =>
      (m.mimetype ?? "").startsWith("image/") || m.thumbnail != null;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final px = (size * MediaQuery.devicePixelRatioOf(c)).ceil();
    final bytes = shows(media)
        ? ref.watch(
            mediaBytesProvider(
              session,
              media.thumbnail ?? media.source,
              width: px,
              height: px,
            ),
          )
        : null;
    // A pinch zoom changes the pixel ratio and so the size to decode: keep
    // the last thumbnail up while the new one loads, or the quote shrinks
    // to its fallback and the chat jumps under the pinch.
    final src = media.thumbnail ?? media.source;
    final last = useRef<(Object, Uint8List)?>(null);
    if (bytes?.value case final data?) last.value = (src, data);
    return switch (last.value) {
      (final s, final data) when s == src && bytes is! AsyncError => ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Image.memory(
          data,
          width: size,
          height: size,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => fallback,
        ),
      ),
      _ => fallback,
    };
  }
}

/// The replied-to message as Beeper places it (Parker 12-08): a pill above
/// the reply on its sender's side, up to two lines, with their [name] over
/// it in their [hue] unless it was yours. It wears threads4's root ghost
/// style: a thin outline and on-surface-variant text.
class ReplyQuoteView extends StatelessWidget {
  const new({
    required this.quote,
    this.name,
    this.hue,
    this.onTap,
    this.session,
    super.key,
  });
  final ReplyQuote quote;

  /// Loads the original's thumbnail when it is a photo or video.
  final LoomSession? session;

  /// Who wrote the original; null when you did.
  final String? name;
  final Color? hue;
  final VoidCallback? onTap;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<ReplyQuote>("quote", quote))
      ..add(StringProperty("name", name))
      ..add(ColorProperty("hue", hue))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap))
      ..add(DiagnosticsProperty<LoomSession?>("session", session));
  }

  @override
  Widget build(BuildContext c) => GestureDetector(
    onTap: onTap,
    behavior: HitTestBehavior.opaque,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (name case final who?)
          Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(14, 0, 14, 3),
            child: Text(
              who,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(12.5, FontWeight.w500, hue),
            ),
          ),
        Container(
          padding: const EdgeInsetsDirectional.fromSTEB(14, 7, 6, 7),
          decoration: BoxDecoration(
            border: Border.all(color: Theme.of(c).colorScheme.outline),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Flexible(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Text(
                    switch (quote.media) {
                      final m? when QuoteThumb.shows(m) => QuoteThumb.label(m),
                      _ => previewOf(plain(quote.body ?? "…")),
                    },
                    style: type(
                      14,
                      FontWeight.w400,
                      Theme.of(c).colorScheme.onSurfaceVariant,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
              if ((session, quote.media) case (final s?, final m?)
                  when QuoteThumb.shows(m))
                QuoteThumb(session: s, media: m),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Swipe to reply (swipe.png, selfreply.png): theirs slide right, yours
/// left; a 44 dp outlined circle with the reply arrow fades in beside the
/// bubble and fills with a haptic tick at the 56 dp threshold, where the
/// swipe stops. Release past it replies; the bubble snaps back in 180 ms
/// on M3's emphasized-decelerate curve, with no overshoot (Eli 12-09). Touch
/// drags it; a mouse drag never does (it selects text, and mice reply from
/// the hover actions). On desktop a sideways trackpad or Shift+wheel scroll
/// pulls it the same way and lets go when the fingers lift: when three
/// deltas in a row shrink into the trackpad's momentum, whose tail is
/// ignored, or after 80 ms without one (Eli 12-03, 12-09).
class SwipeToReply extends HookWidget {
  const new({
    required this.own,
    required this.onReply,
    required this.child,
    super.key,
  });
  final bool own;
  final VoidCallback onReply;
  final Widget child;

  static const threshold = 56.0;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("own", own))
      ..add(ObjectFlagProperty<VoidCallback>.has("onReply", onReply));
  }

  @override
  Widget build(BuildContext c) {
    final back = useAnimationController(
      duration: const Duration(milliseconds: 180),
    );
    final dx = useState<double>(0);
    final from = useRef<double>(0);
    useEffect(() {
      void tick() => dx.value =
          from.value * (1 - Easing.emphasizedDecelerate.transform(back.value));
      back.addListener(tick);
      return () => back.removeListener(tick);
    }, const []);
    final sign = own ? -1.0 : 1.0;
    final pulled = (dx.value * sign).clamp(0.0, threshold);
    final armed = pulled >= threshold;
    final s = Theme.of(c).colorScheme;
    void pull(double by) {
      final was = (dx.value * sign) >= threshold;
      dx.value = ((dx.value + by) * sign).clamp(0.0, threshold) * sign;
      if (!was && (dx.value * sign) >= threshold) {
        unawaited(HapticFeedback.selectionClick());
      }
    }

    void release() {
      if ((dx.value * sign) >= threshold) onReply();
      if (dx.value == 0) return;
      from.value = dx.value;
      back.forward(from: 0);
    }

    final scrollEnd = useRef<Timer?>(null);
    // The last sideways delta, how many shrank in a row, and whether this
    // scroll has let go and only its momentum is still arriving.
    final lastDx = useRef<double>(0);
    final shrinking = useRef(0);
    final coasting = useRef(false);
    useEffect(() => () => scrollEnd.value?.cancel(), const []);
    return Listener(
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent) return;
        final d = e.scrollDelta;
        // Only a clearly sideways scroll; vertical scrolling stays the list's.
        if (d.dx.abs() <= 2 * d.dy.abs() || d.dx == 0) return;
        GestureBinding.instance.pointerSignalResolver.register(e, (_) {
          scrollEnd.value?.cancel();
          scrollEnd.value = Timer(const Duration(milliseconds: 80), () {
            coasting.value = false;
            lastDx.value = 0;
            shrinking.value = 0;
            release();
          });
          if (coasting.value) return;
          // Momentum: three deltas in a row, each smaller than the last.
          // A slowing finger rarely does that; the fingers are up.
          shrinking.value = d.dx.abs() < lastDx.value.abs() * .9
              ? shrinking.value + 1
              : 0;
          lastDx.value = d.dx;
          if (shrinking.value >= 3 && dx.value != 0) {
            coasting.value = true;
            release();
            return;
          }
          back.stop();
          // The content follows the fingers, against the scroll delta.
          pull(-d.dx);
        });
      },
      child: RawGestureDetector(
      gestures: {
        _ReplyDrag: GestureRecognizerFactoryWithHandlers<_ReplyDrag>(
          _ReplyDrag.new,
          (drag) {
            drag
              .._sign = sign
              ..gestureSettings = MediaQuery.gestureSettingsOf(c)
              ..supportedDevices = const {
                PointerDeviceKind.touch,
                PointerDeviceKind.stylus,
                PointerDeviceKind.invertedStylus,
              }
              ..onlyAcceptDragOnThreshold = true
              ..onStart = (_) { back.stop(); }
                ..onUpdate = (d) {
                  pull(d.delta.dx);
                }
                ..onEnd = (_) {
                  release();
                };
          },
        ),
      },
      child: Stack(
        clipBehavior: Clip.none,
        alignment: own ? Alignment.centerRight : Alignment.centerLeft,
        children: [
          if (pulled > 4)
            Positioned(
              left: own ? null : 0,
              right: own ? 0 : null,
              width: pulled,
              child: Opacity(
                opacity: (pulled / threshold).clamp(0.0, 1.0),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: armed ? s.secondaryContainer : null,
                      border: Border.all(color: s.outlineVariant, width: 1.5),
                    ),
                    child: Icon(
                      Icons.reply_rounded,
                      size: 24,
                      color: armed
                          ? s.onSecondaryContainer
                          : s.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          Transform.translate(offset: Offset(dx.value, 0), child: child),
        ],
      ),
      ),
    );
  }
}

class _ReplyDrag extends HorizontalDragGestureRecognizer {
  late double _sign;

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind kind,
    double? slop,
  ) {
    if (!super.hasSufficientGlobalDistanceToAccept(kind, slop)) return false;
    if (globalDistanceMoved * _sign > 0) return true;
    resolve(GestureDisposition.rejected);
    return false;
  }
}

/// [joined]: the line reaches this bubble from the message it replies to,
/// so the line alone marks the reply and the bubble needs no quote pill.
typedef ReplyLine = ({bool into, bool onward, bool hook, bool joined});

/// One gutter lane, in timeline order. Extend a drawn thread at any of
/// its hooked bubbles, never at a row it only passes behind. When two
/// unrelated spans compete for the lane, keep the first completed span;
/// the other reply keeps its quote pill. A span joins bubbles that sit
/// beside the gutter ([gutter]) and your bubbles ([ringed]); [ThreadLine]
/// draws it beside each on its empty side.
/// The line is the only reply marker (Eli 12-09), so a reply keeps its
/// pill only when no line reaches it; one quoting a photo further up keeps
/// its pill and gets no line.
List<ReplyLine> nearbyReplyLines(
  List<Event> events, {
  required bool Function(Event) gutter,
  bool Function(Event)? ringed,
}) {
  final lines = List.filled(events.length, (
    into: false,
    onward: false,
    hook: false,
    joined: false,
  ));
  var start = 0;
  var end = -1;
  for (var b = 0; b < events.length; b++) {
    final event = events[b];
    final original = event.reply?.eventId;
    if (original == null ||
        event.delivery == Delivery.system ||
        !gutter(event) && !(ringed?.call(event) ?? false)) {
      continue;
    }
    for (var a = b - 1; a >= 0 && b - a <= 6; a--) {
      if (events[a].delivery == Delivery.system) break;
      if (events[a].eventId != original || events[a].roomId != event.roomId) {
        continue;
      }
      if (!gutter(events[a]) && !(ringed?.call(events[a]) ?? false)) break;
      // A reply to a photo further up keeps its quote pill (Eli 12-09), which
      // marks it already and sits where the line would run.
      if (event.reply?.media != null && a < b - 1) break;
      if (a <= end && (a < start || !lines[a].hook)) break;
      if (a > end) start = a;
      end = b;
      for (var k = a; k <= b; k++) {
        final old = lines[k];
        lines[k] = (
          into: old.into || k > a,
          onward: old.onward || k < b,
          hook: old.hook || k == a || k == b,
          joined: old.joined || k == b,
        );
      }
      break;
    }
  }
  return lines;
}

/// The Chats thread line: a 2.75 dp stroke in the mocks' muted tone
/// (outline at 60%) joining a quoted reply to its original, placed as
/// OpenBubbles places it (Parker 12-11): in the empty space opposite each
/// bubble, left of yours and right of others', so it switches sides, in the
/// gap between rows, where the sender changes. It meets each bubble it
/// joins with a horizontal stub at the bubble's middle, through rounded
/// corners (radius half the bubble's height, at most 30). Where it carries
/// on past a bubble it joins, it loops out to it (#318); past any other row
/// it runs straight. [into] means the line enters from the row above,
/// [onward] that it leaves below; [mine] that this row's bubble is yours
/// and [aboveMine] that the row above's was. [x] is the stroke's inset from
/// its edge, and [gap] the spacing above this row that the line bridges.
class ThreadLine extends HookWidget {
  const new({
    required this.into,
    required this.onward,
    required this.hook,
    required this.x,
    required this.gap,
    required this.buildRow,
    this.mine = false,
    this.aboveMine = false,
    this.span = double.infinity,
    this.from,
    super.key,
  });

  /// How far from its side a bubble can reach, face column included: the
  /// lanes sit just past it, not at the edges of a wide window.
  final double span;
  final bool into;
  final bool onward;
  final bool hook;
  final bool mine;
  final bool aboveMine;

  /// Where the line starts instead of at the bubble: the original's face
  /// beside your reply's pill, as in the threadsend1 mock and Beeper.
  final GlobalKey? from;
  final double x;
  final double gap;
  final Widget Function(Key bubbleKey) buildRow;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<bool>("into", into))
      ..add(DiagnosticsProperty<bool>("onward", onward))
      ..add(DiagnosticsProperty<bool>("hook", hook))
      ..add(DiagnosticsProperty<bool>("mine", mine))
      ..add(DiagnosticsProperty<bool>("aboveMine", aboveMine))
      ..add(DiagnosticsProperty<GlobalKey?>("from", from))
      ..add(ObjectFlagProperty<Widget Function(Key)>.has("buildRow", buildRow))
      ..add(DoubleProperty("x", x))
      ..add(DoubleProperty("span", span))
      ..add(DoubleProperty("gap", gap));
  }

  @override
  Widget build(BuildContext c) {
    final key = useMemoized(GlobalKey.new);
    final bubble = useMemoized(() => () {
      final anchor = key.currentContext;
      final box = anchor is RenderObjectElement && anchor.mounted ? anchor.renderObject : null;
      final row = c.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize || row is! RenderBox || !row.attached) return null;
      return box.localToGlobal(Offset.zero, ancestor: row) & box.size;
    });
    final start = useMemoized(() => () {
      final face = from?.currentContext?.findRenderObject();
      final row = c.findRenderObject();
      if (face is! RenderBox || !face.attached || !face.hasSize || row is! RenderBox || !row.attached) return null;
      return face.localToGlobal(face.size.bottomCenter(Offset.zero), ancestor: row).dy;
    }, [from]);
    return CustomPaint(
    painter: !into && !onward && !(mine && from != null)
        ? null
        : _ThreadPainter(
            into: into,
            onward: onward,
            hook: hook,
            mine: mine,
            aboveMine: aboveMine,
            start: from == null ? null : start,
            bubble: hook || from != null ? bubble : null,
            x: x,
            span: span,
            gap: gap,
            // The mocks' line: the outline tone at 60% (threadcont fades the
            // whole layer to .6), flattened onto the background so the
            // strokes of neighbouring rows don't darken where they meet.
            color: Color.alphaBlend(
              Theme.of(c).colorScheme.outline.withValues(alpha: .6),
              Theme.of(c).colorScheme.surface,
            ),
            rtl: Directionality.of(c) == TextDirection.rtl,
          ),
    child: buildRow(key),
  );
  }
}

class _ThreadPainter extends CustomPainter {
  const new({
    required this.into,
    required this.onward,
    required this.hook,
    required this.mine,
    required this.aboveMine,
    required this.start,
    required this.bubble,
    required this.x,
    required this.span,
    required this.gap,
    required this.color,
    required this.rtl,
  });
  final bool into;
  final bool onward;
  final bool hook;
  final bool mine;
  final bool aboveMine;
  final double? Function()? start;
  final bool rtl;
  final Rect? Function()? bubble;
  final double x;
  final double span;
  final double gap;
  final Color color;

  /// The line's x beside a bubble that is yours or not: the start edge for
  /// yours (right-aligned), the end edge for others'.
  double _lane(Size size, bool yours) => yours != rtl
      ? math.max(x, size.width - span)
      : math.min(size.width - x, span);

  @override
  void paint(Canvas canvas, Size size) {
    final h = size.height;
    final px = _lane(size, mine);
    // Toward the bubble.
    final dir = px < size.width / 2 ? 1.0 : -1.0;
    final box = bubble?.call();
    final mid = box?.center.dy ?? h / 2;
    // The stub stops just short of the bubble's facing edge.
    final edge = box == null
        ? px + dir * 16
        : dir > 0
        ? box.left - 4
        : box.right + 4;
    final reach = (edge - px) * dir;
    // OpenBubbles' corner: half the bubble's height, at most 30.
    final corner = math.min<double>(30, (box?.height ?? 32) / 2);
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.75
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final path = Path();
    // A quarter circle from the end of a straight run, turning the corner
    // at (cx, cy).
    void turn(double cx, double cy, double ex, double ey) =>
        path.conicTo(cx, cy, ex, ey, math.sqrt1_2);

    double top;
    if (into) {
      final above = _lane(size, aboveMine);
      path.moveTo(above, -gap);
      top = -gap;
      if (above != px) {
        // The sender changed: cross over in the gap above this row.
        final cy = -gap / 2;
        final r = math.min(gap / 2, (px - above).abs() / 2);
        final s = px > above ? 1.0 : -1.0;
        path.lineTo(above, cy - r);
        turn(above, cy, above + s * r, cy);
        path.lineTo(px - s * r, cy);
        turn(px, cy, px, cy + r);
        top = cy + r;
      }
    } else if (start?.call() case final face?) {
      // From the face beside your reply's pill.
      top = math.min(face + 4, mid - 3);
      path.moveTo(px, top);
    } else {
      // The line starts at this bubble: a stub out of it, then down.
      final r = math.max<double>(0, math.min(corner, math.min(reach, h - mid)));
      path
        ..moveTo(px + dir * math.max(reach, r), mid)
        ..lineTo(px + dir * r, mid);
      turn(px, mid, px, mid + r);
      path.lineTo(px, h);
      canvas.drawPath(path, paint);
      return;
    }
    if (!hook && start == null) {
      // Past a row that isn't in the thread: straight on.
      path.lineTo(px, h);
      canvas.drawPath(path, paint);
      return;
    }
    if (!onward) {
      // Ends at the reply: round into a stub to its middle.
      final r = math.max<double>(0, math.min(corner, math.min(reach, mid - top)));
      path.lineTo(px, mid - r);
      turn(px, mid, px + dir * r, mid);
      path.lineTo(px + dir * math.max(reach, r), mid);
      canvas.drawPath(path, paint);
      return;
    }
    // Carries on past a bubble it joins: threadcont's loop beside it (#318),
    // the run stopping 8 above its middle, curling 10 toward it and carrying
    // on from 3 below, with one stub from the curl to the bubble.
    path
      ..lineTo(px, mid - 8)
      ..cubicTo(px, mid + 4, px + dir * 10, mid + 6, px + dir * 10, mid - 1)
      ..cubicTo(px + dir * 10, mid - 8, px - dir, mid - 6, px, mid + 3)
      ..lineTo(px, h)
      ..moveTo(px + dir * 10, mid - 1)
      ..lineTo(px + dir * math.max(reach, 10), mid - 1);
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_ThreadPainter o) =>
      o.into != into ||
      o.onward != onward ||
      o.hook != hook ||
      o.mine != mine ||
      o.aboveMine != aboveMine ||
      o.start != start ||
      o.bubble != bubble ||
      o.x != x ||
      o.span != span ||
      o.gap != gap ||
      o.color != color ||
      o.rtl != rtl;
}

/// The line under your message, per msgstates2: "Sending…" with a clock while
/// in flight; "Tap to retry" in the error colour when it failed; otherwise
/// "Seen by Janet" under the last of your messages each reader read, like
/// Beeper's (Parker 12-08): two names, then a count; tap for the full list.
class DeliveryLine extends StatelessWidget {
  const new({
    required this.event,
    required this.readers,
    required this.names,
    required this.face,
    super.key,
  });
  final Event event;

  /// Readers whose last read is at or after this message (and before your
  /// next one), so each face appears once.
  final List<ReadReceipt> readers;
  final String Function(String userId) names;

  /// A reader's photo at a size, falling back to their initial.
  final Widget Function(String userId, double size) face;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Event>("event", event))
      ..add(IterableProperty<ReadReceipt>("readers", readers))
      ..add(ObjectFlagProperty<String Function(String)>.has("names", names))
      ..add(
        ObjectFlagProperty<Widget Function(String, double)>.has("face", face),
      );
  }

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final small = type(12, FontWeight.w500, muted(c)).merge(figures);
    switch (event.delivery) {
      case Delivery.queued:
        return _row([
          Icon(Symbols.schedule_rounded, size: 14, color: muted(c)),
          const SizedBox(width: 4),
          Text("Sending…", style: small),
        ]);
      case Delivery.failed:
        return _row([
          Icon(Symbols.error_rounded, size: 14, color: scheme.error, fill: 1),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              // A permanent bridge rejection has nothing to retry.
              event.rejected ?? "Tap to retry",
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: small.copyWith(color: scheme.error),
            ),
          ),
        ]);
      case Delivery.received ||
          Delivery.sent ||
          Delivery.delivered ||
          Delivery.read ||
          Delivery.system:
    }
    // Beeper's "Seen by" line (Parker 12-08): up to two names, then a count
    // of people, so accounts that share a name count once; the sheet still
    // lists each account.
    final who = {for (final r in readers) names(r.userId)}.toList();
    final seen = switch (who) {
      [final a] => a,
      [final a, final b] => "$a and $b",
      _ => "${who.take(2).join(", ")} and ${who.length - 2} more",
    };
    return GestureDetector(
      onTap: () => showModalBottomSheet<void>(
        context: c,
        showDragHandle: true,
        builder: (c) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final r in readers)
                ListTile(
                  leading: face(r.userId, 36),
                  title: Text(names(r.userId)),
                  subtitle: r.ts == null
                      ? null
                      : Text(
                          "Read ${clock(DateTime.fromMillisecondsSinceEpoch(r.ts!.toInt()))}",
                        ),
                ),
            ],
          ),
        ),
      ),
      child: Semantics(
        label: "Read by ${who.join(", ")}",
        child: _row([Text("Seen by $seen", style: small)]),
      ),
    );
  }

  Widget _row(List<Widget> children) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 3, 4, 0),
    child: Row(mainAxisSize: MainAxisSize.min, children: children),
  );
}

/// A reader's initial in a circle. The core does not expose member avatars
/// yet, so faces are initials.
class Face extends StatelessWidget {
  const new(this.name, {required this.size, super.key});
  final String name;
  final double size;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("name", name))
      ..add(DoubleProperty("size", size));
  }

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final letter = name.replaceFirst("@", "").characters.firstOrNull ?? "?";
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.tertiaryContainer,
        shape: BoxShape.circle,
        border: Border.all(color: scheme.surface, width: size > 20 ? 0 : 1.5),
      ),
      child: Text(
        letter.toUpperCase(),
        style: TextStyle(
          fontSize: size * .5,
          height: 1,
          color: scheme.onTertiaryContainer,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
