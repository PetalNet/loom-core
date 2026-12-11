import "dart:async";
import "dart:math" as math;

import "package:flutter/services.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:path_provider/path_provider.dart";
import "package:share_plus/share_plus.dart";

import "package:video_player/video_player.dart";

import "../../../../ago.dart";
import "../../../../providers.dart";
import "../../../../style.dart";
import "../data/copy_image.dart";
import "../data/video_source.dart";

/// Lightbox A (stock2, 8) with the locked extras (lightbox2): black, the
/// sender and time up top, swipe between the chat's photos, a thumbnail
/// strip, and Reply, React, Share and Save in the reaction-bar pill.
/// Pinch or double-tap zooms; the chrome hides and a minimap and the zoom
/// level show. On Android, tap a photo to toggle the controls. Swipe up
/// (or Info in the menu) opens the Info sheet (lbinfo).
class Lightbox extends HookWidget {
  const new({
    required this.session,
    required this.items,
    required this.initial,
    required this.sender,
    required this.avatar,
    required this.network,
    required this.reacts,
    required this.onReply,
    required this.onReact,
    super.key,
  });
  final LoomSession session;

  /// The chat's photo messages, oldest first.
  final List<Event> items;
  final int initial;

  /// The sender's name for an event ("You" for your own).
  final String Function(Event) sender;

  /// The sender's 32 dp avatar for the header (lightbox2).
  final Widget Function(Event) avatar;

  /// The network an event came through.
  final Network Function(Event) network;

  /// Whether an event's network takes reactions (#35).
  final bool Function(Event) reacts;
  final ValueChanged<Event> onReply;
  final ValueChanged<Event> onReact;

  static Future<void> open(
    BuildContext c, {
    required LoomSession session,
    required List<Event> items,
    required Event at,
    required String Function(Event) sender,
    required Widget Function(Event) avatar,
    required Network Function(Event) network,
    required bool Function(Event) reacts,
    required ValueChanged<Event> onReply,
    required ValueChanged<Event> onReact,
  }) => Navigator.of(c, rootNavigator: true).push(
    PageRouteBuilder<void>(
      transitionDuration: c.motion,
      reverseTransitionDuration: c.motion,
      pageBuilder: (_, _, _) => Lightbox(
        session: session,
        items: items,
        initial: math.max(0, items.indexWhere((e) => e.id == at.id)),
        sender: sender,
        avatar: avatar,
        network: network,
        reacts: reacts,
        onReply: onReply,
        onReact: onReact,
      ),
      transitionsBuilder: (_, a, _, child) =>
          FadeTransition(opacity: a, child: child),
    ),
  );

  @override
  Widget build(BuildContext c) {
    final page = useState(initial);
    final pager = usePageController(initialPage: initial);
    final scale = useState<double>(1);
    final view = useState<Rect?>(null);
    final hidePhotoControls = useState(false);
    // What Save, Share or Copy did, in place of the subtitle for a few
    // seconds (no snackbars, Eli).
    final notice = useState<String?>(null);
    useEffect(() {
      if (notice.value == null) return null;
      final t = Timer(const Duration(seconds: 4), () => notice.value = null);
      return t.cancel;
    }, [notice.value]);
    void say(String text) {
      if (c.mounted) notice.value = text;
    }

    final e = items[page.value];
    final media = e.media!;
    final zoomed = scale.value > 1.02;
    final android = !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
    final controlsHidden =
        zoomed || (hidePhotoControls.value && !_isVideo(media));
    final now = DateTime.now();
    final w = media.width ?? 0;
    final h = media.height ?? 0;
    final odd = w > 0 && h > 0 && (h / w > 2.2 || w / h > 2.5);
    final subtitle = [
      "${dayLabel(e.time, now)} ${clock(e.time)}",
      if (media.durationMs case final d?)
        _length(Duration(milliseconds: d.toInt())),
      if (odd) "$w × $h",
      if (items.length > 1) "${page.value + 1} of ${items.length}",
    ].join(" · ");
    void close() => Navigator.pop(c);
    void info() => unawaited(_info(c, e, say));
    void toggleControls() => hidePhotoControls.value = !hidePhotoControls.value;
    void act(ValueChanged<Event> f) {
      close();
      f(e);
    }

    const white = Colors.white;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): close,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            pager.previousPage(duration: c.motion, curve: Curves.ease),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            pager.nextPage(duration: c.motion, curve: Curves.ease),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    onVerticalDragEnd: zoomed
                        ? null
                        : (d) {
                            if ((d.primaryVelocity ?? 0) < -300) info();
                            if ((d.primaryVelocity ?? 0) > 600) close();
                          },
                    child: PageView.builder(
                      controller: pager,
                      physics: zoomed
                          ? const NeverScrollableScrollPhysics()
                          : null,
                      itemCount: items.length,
                      onPageChanged: (i) {
                        page.value = i;
                        scale.value = 1;
                        view.value = null;
                      },
                      itemBuilder: (_, i) => _isVideo(items[i].media!)
                          ? _Video(
                              key: ValueKey(items[i].id),
                              session: session,
                              media: items[i].media!,
                              // Clear the strip, dots and pill below.
                              bottom: items.length > 1 ? 164 : 88,
                            )
                          : _Photo(
                              key: ValueKey(items[i].id),
                              session: session,
                              media: items[i].media!,
                              onTap: android && !zoomed ? toggleControls : null,
                              onZoom: (s, r) {
                                scale.value = s;
                                view.value = r;
                              },
                            ),
                    ),
                  ),
                ),
                // Header: close, sender and time, menu.
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: AnimatedOpacity(
                    opacity: controlsHidden ? 0 : 1,
                    duration: c.motion,
                    child: IgnorePointer(
                      ignoring: controlsHidden,
                      child: ColoredBox(
                        color: Colors.black.withValues(alpha: .6),
                        child: SizedBox(
                          height: 64,
                          child: Row(
                            children: [
                              const SizedBox(width: 4),
                              IconButton(
                                tooltip: "Close",
                                color: white,
                                onPressed: close,
                                icon: const Icon(Symbols.close_rounded),
                              ),
                              const SizedBox(width: 4),
                              avatar(e),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      sender(e),
                                      style: type(16, FontWeight.w500, white),
                                    ),
                                    Text(
                                      notice.value ?? subtitle,
                                      style: type(
                                        12,
                                        FontWeight.w400,
                                        white.withValues(alpha: .75),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              PopupMenuButton<String>(
                                tooltip: "More",
                                iconColor: white,
                                onSelected: (v) => switch (v) {
                                  "Info" => info(),
                                  "Copy image" => unawaited(_copy(e, say)),
                                  _ => unawaited(_save(e, say)),
                                },
                                itemBuilder: (_) => [
                                  for (final v in [
                                    "Info",
                                    if (canCopyImage && !_isVideo(media))
                                      "Copy image",
                                    "Save",
                                  ])
                                    PopupMenuItem(value: v, child: Text(v)),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                // Zoom: a minimap of where you are, and the zoom level.
                if (zoomed) ...[
                  if (view.value case final r?)
                    Positioned(
                      top: 16,
                      left: 16,
                      child: _Minimap(session: session, media: media, view: r),
                    ),
                  Positioned(
                    bottom: 24,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: _Pill(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 6,
                          ),
                          child: Text(
                            "${scale.value.toStringAsFixed(1)}×",
                            style: type(13, FontWeight.w500, white),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 16,
                  child: AnimatedOpacity(
                    opacity: controlsHidden ? 0 : 1,
                    duration: c.motion,
                    child: IgnorePointer(
                      ignoring: controlsHidden,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (items.length > 1)
                            _Strip(
                              session: session,
                              items: items,
                              current: page.value,
                              onPick: (i) => pager.animateToPage(
                                i,
                                duration: c.motion,
                                curve: Curves.ease,
                              ),
                            ),
                          const SizedBox(height: 12),
                          // Page dots (stock2, 8): the current photo is a
                          // wide pill, the rest small dots.
                          if (items.length > 1) ...[
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              spacing: 6,
                              children: [
                                for (
                                  var i = 0;
                                  i < math.min(items.length, 9);
                                  i++
                                )
                                  AnimatedContainer(
                                    duration: c.motion,
                                    width: i == math.min(page.value, 8)
                                        ? 16
                                        : 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: i == math.min(page.value, 8)
                                          ? white
                                          : white.withValues(alpha: .4),
                                      borderRadius: BorderRadius.circular(3),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 12),
                          ],
                          _Pill(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                for (final (label, icon, f) in [
                                  (
                                    "Reply",
                                    Symbols.reply_rounded,
                                    () => act(onReply),
                                  ),
                                  if (reacts(e))
                                    (
                                      "React",
                                      Symbols.add_reaction_rounded,
                                      () => act(onReact),
                                    ),
                                  (
                                    "Share",
                                    Symbols.share_rounded,
                                    () => unawaited(_share(e, say)),
                                  ),
                                  (
                                    "Save",
                                    Symbols.download_rounded,
                                    () => unawaited(_save(e, say)),
                                  ),
                                ])
                                  TextButton.icon(
                                    style: TextButton.styleFrom(
                                      foregroundColor: white,
                                      textStyle: type(14, FontWeight.w500),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                      ),
                                    ),
                                    onPressed: f,
                                    icon: Icon(icon, size: 20),
                                    label: Text(label),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<Uint8List> _bytes(Event e) async =>
      Uint8List.fromList(await session.mediaBytes(source: e.media!.source));

  String _mime(MediaInfo m) => m.mimetype ?? "image/jpeg";

  Future<void> _save(Event e, ValueChanged<String> say) async {
    try {
      final m = e.media!;
      final file = XFile.fromData(
        await _bytes(e),
        mimeType: _mime(m),
        name: m.filename,
      );
      if (kIsWeb) {
        // On the web saveTo downloads the file through the browser.
        await file.saveTo(m.filename);
      } else {
        final dir =
            await getDownloadsDirectory() ??
            await getApplicationDocumentsDirectory();
        await file.saveTo("${dir.path}/${m.filename}");
      }
      say("Saved ${m.filename}");
    } on Object {
      say("Could not save this photo.");
    }
  }

  Future<void> _share(Event e, ValueChanged<String> say) async {
    try {
      final m = e.media!;
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              await _bytes(e),
              mimeType: _mime(m),
              name: m.filename,
            ),
          ],
          fileNameOverrides: [m.filename],
        ),
      );
      if (result.status == ShareResultStatus.unavailable) {
        say("Sharing isn't available here. Use Save instead.");
      }
    } on Object {
      say("Sharing isn't available here. Use Save instead.");
    }
  }

  Future<void> _copy(Event e, ValueChanged<String> say) async {
    try {
      await copyImage(await _bytes(e));
      say("Image copied");
    } on Object {
      say("Could not copy this image.");
    }
  }

  /// The Info sheet (lbinfo): quick actions, then what Loom knows about the
  /// file and how it arrived. Rows only show for data Loom actually has.
  Future<void> _info(
    BuildContext c,
    Event e,
    ValueChanged<String> say,
  ) => showModalBottomSheet<void>(
    context: c,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: Theme.of(c).colorScheme.surfaceContainerLow,
    constraints: const BoxConstraints(maxWidth: 480),
    builder: (s) {
      final m = e.media!;
      final cs = Theme.of(s).colorScheme;
      final net = network(e);
      Widget row(IconData icon, String title, [String? detail]) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
        child: Row(
          spacing: 16,
          children: [
            Icon(icon, size: 22, color: cs.onSurfaceVariant),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: type(15, FontWeight.w400, cs.onSurface)),
                  if (detail != null)
                    Text(
                      detail,
                      style: type(12.5, FontWeight.w400, cs.onSurfaceVariant),
                    ),
                ],
              ),
            ),
          ],
        ),
      );
      Widget head(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
        child: Text(t, style: type(13, FontWeight.w600, cs.onSurfaceVariant)),
      );
      final size = [
        if (m.width != null && m.height != null) "${m.width} × ${m.height}",
        if (m.size case final b?) _bytesLabel(b.toInt()),
      ].join(" · ");
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  spacing: 8,
                  children: [
                    for (final (label, icon, f) in [
                      (
                        "Copy image",
                        Symbols.content_copy_rounded,
                        canCopyImage
                            ? () {
                                Navigator.pop(s);
                                unawaited(_copy(e, say));
                              }
                            : null,
                      ),
                      // Text detection, editing and similar-photo search
                      // need on-device tools Loom does not have yet.
                      ("Text", Symbols.document_scanner_rounded, null),
                      ("Edit", Symbols.crop_rounded, null),
                      ("Similar", Symbols.image_search_rounded, null),
                    ])
                      Expanded(
                        child: Tooltip(
                          message: f == null
                              ? "$label isn't available yet"
                              : label,
                          child: Opacity(
                            opacity: f == null ? .38 : 1,
                            child: Material(
                              color: cs.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(16),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: f,
                                child: SizedBox(
                                  height: 72,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    spacing: 6,
                                    children: [
                                      Icon(icon, size: 22, color: cs.onSurface),
                                      Text(
                                        label,
                                        style: type(
                                          12.5,
                                          FontWeight.w500,
                                          cs.onSurface,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              head("About"),
              row(
                Symbols.schedule_rounded,
                "Sent ${dayLabel(e.time, DateTime.now())} · ${clock(e.time)}",
                sender(e),
              ),
              row(
                Symbols.image_rounded,
                size.isEmpty ? m.filename : size,
                [if (size.isNotEmpty) m.filename, ?m.mimetype].join(" · "),
              ),
              head("Delivery"),
              row(
                Symbols.sync_alt_rounded,
                net == Network.matrix
                    ? "Came through Matrix"
                    : "Came through ${net.label}",
                net == Network.matrix ? "Sent directly" : "via a Beeper bridge",
              ),
            ],
          ),
        ),
      );
    },
  );

  static String _bytesLabel(int b) => b >= 1 << 20
      ? "${(b / (1 << 20)).toStringAsFixed(1)} MB"
      : "${(b / 1024).round()} KB";

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(IterableProperty<Event>("items", items))
      ..add(IntProperty("initial", initial))
      ..add(ObjectFlagProperty<String Function(Event)>.has("sender", sender))
      ..add(ObjectFlagProperty<Widget Function(Event)>.has("avatar", avatar))
      ..add(ObjectFlagProperty<Network Function(Event)>.has("network", network))
      ..add(ObjectFlagProperty<bool Function(Event)>.has("reacts", reacts))
      ..add(ObjectFlagProperty<ValueChanged<Event>>.has("onReply", onReply))
      ..add(ObjectFlagProperty<ValueChanged<Event>>.has("onReact", onReact));
  }
}

/// The density a PNG declares in its pHYs chunk, as a device scale
/// (144 dpi is 2), or null when it declares none or is not a PNG.
double? declaredScale(Uint8List b) {
  if (b.length < 8 || b[0] != 0x89 || b[1] != 0x50) return null;
  final d = ByteData.sublistView(b);
  var i = 8;
  while (i + 8 <= b.length) {
    final len = d.getUint32(i);
    final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
    if (type == "IDAT" || type == "IEND") return null;
    if (type == "pHYs" && len == 9 && i + 17 <= b.length) {
      // Unit 1 is metres; 72 dpi is about 2835 px/m.
      if (b[i + 16] != 1) return null;
      final s = d.getUint32(i + 8) / 2834.6;
      // Round to the nearest half: 72 dpi is 1, 144 is 2, 216 is 3.
      final r = (s * 2).round() / 2;
      return r >= 1 ? r : null;
    }
    i += 12 + len;
  }
  return null;
}

final _retinaHint = RegExp(r"@2x(?=\.|$)", caseSensitive: false);

/// Image pixels per logical pixel at natural size (#159).
double imageScale(
  Uint8List b,
  double devicePixelRatio, {
  String? filename,
  String? source,
}) {
  if (declaredScale(b) case final scale?) return scale;
  if (_retinaHint.hasMatch(filename ?? "") ||
      (source != null &&
          _retinaHint.hasMatch(
            Uri.tryParse(source)?.pathSegments.lastOrNull ?? "",
          ))) {
    return 2;
  }
  return devicePixelRatio;
}

class _Photo extends HookConsumerWidget {
  const new({
    required this.session,
    required this.media,
    required this.onTap,
    required this.onZoom,
    super.key,
  });
  final LoomSession session;
  final MediaInfo media;
  final VoidCallback? onTap;

  /// Zoom level and the visible part of the page, as fractions of it.
  final void Function(double scale, Rect view) onZoom;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final bytes = ref.watch(mediaBytesProvider(session, media.source));
    final ctrl = useTransformationController();
    final tick = useSingleTickerProvider();
    final anim = useMemoized(
      () => AnimationController(vsync: tick, duration: c.motion),
    );
    useEffect(() => anim.dispose, const []);
    final tap = useRef<Offset>(Offset.zero);
    final last = useRef<VoidCallback?>(null);
    final w = media.width ?? 0;
    final h = media.height ?? 0;
    final dpr = MediaQuery.devicePixelRatioOf(c);
    return LayoutBuilder(
      builder: (c, box) {
        final size = box.biggest;
        void report() {
          final m = ctrl.value;
          final s = m.getMaxScaleOnAxis();
          final inv = Matrix4.inverted(m);
          final tl = MatrixUtils.transformPoint(inv, Offset.zero);
          final br = MatrixUtils.transformPoint(
            inv,
            Offset(size.width, size.height),
          );
          onZoom(
            s,
            Rect.fromLTRB(
              tl.dx / size.width,
              tl.dy / size.height,
              br.dx / size.width,
              br.dy / size.height,
            ),
          );
        }

        if (bytes.value case final data?) {
          final px = imageScale(
            data,
            dpr,
            filename: media.filename,
            source: media.source,
          );
          final openingScale = math.min(
            1,
            math.min(
              w > 0 ? size.width * px / w : 1.0,
              h > 0 ? size.height * px / h : 1.0,
            ),
          );
          final image = FittedBox(
            fit: BoxFit.scaleDown,
            child: ValueListenableBuilder(
              valueListenable: ctrl,
              builder: (_, transform, _) {
                // After opening, keep smooth sampling until a zoom makes a
                // source pixel larger than a physical display pixel.
                final zoom = transform.getMaxScaleOnAxis();
                final magnified =
                    zoom > 1 && openingScale * zoom * dpr / px > 1;
                return Image.memory(
                  data,
                  scale: px,
                  gaplessPlayback: true,
                  filterQuality: magnified
                      ? FilterQuality.none
                      : FilterQuality.high,
                );
              },
            ),
          );
          // Keep #159's scrolling for extreme aspect ratios. Only constrain
          // the cross axis in that layout, and never stretch the image.
          final tall = w > 0 && h > 0 && h / w > 2.2;
          final wide = w > 0 && h > 0 && w / h > 2.5;
          if (tall || wide) {
            return GestureDetector(
              onTap: onTap,
              child: SingleChildScrollView(
                scrollDirection: tall ? Axis.vertical : Axis.horizontal,
                child: SizedBox(
                  width: tall ? size.width : null,
                  height: wide ? size.height : null,
                  child: Center(child: image),
                ),
              ),
            );
          }
          return GestureDetector(
            onTap: onTap,
            onDoubleTapDown: (d) => tap.value = d.localPosition,
            onDoubleTap: () {
              final zoomed = ctrl.value.getMaxScaleOnAxis() > 1.02;
              final p = tap.value;
              const s = 2.5;
              final end = zoomed
                  ? Matrix4.identity()
                  : (Matrix4.identity()
                      ..translateByDouble(
                        -p.dx * (s - 1),
                        -p.dy * (s - 1),
                        0,
                        1,
                      )
                      ..scaleByDouble(s, s, 1, 1));
              final tween = Matrix4Tween(begin: ctrl.value, end: end);
              void step() {
                ctrl.value = tween.evaluate(
                  CurveTween(curve: Curves.easeOut).animate(anim),
                );
                report();
              }

              // Only the newest double-tap drives the animation.
              if (last.value case final old?) anim.removeListener(old);
              last.value = step;
              anim
                ..addListener(step)
                ..forward(from: 0);
            },
            child: InteractiveViewer(
              transformationController: ctrl,
              maxScale: 6,
              onInteractionUpdate: (_) => report(),
              onInteractionEnd: (_) => report(),
              child: SizedBox.fromSize(
                size: size,
                child: Center(child: image),
              ),
            ),
          );
        }
        return Center(
          child: bytes.hasError
              ? Text(
                  "Could not load this photo.",
                  style: type(14, FontWeight.w400, Colors.white),
                )
              : const CircularProgressIndicator(color: Colors.white),
        );
      },
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap))
      ..add(
        ObjectFlagProperty<void Function(double, Rect)>.has("onZoom", onZoom),
      );
  }
}

/// Where you are in a zoomed photo: the page in miniature, the visible part
/// outlined.
class _Minimap extends HookConsumerWidget {
  const new({required this.session, required this.media, required this.view});
  final LoomSession session;
  final MediaInfo media;
  final Rect view;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final bytes = ref.watch(mediaBytesProvider(session, media.source));
    final page = MediaQuery.sizeOf(c);
    const width = 72.0;
    final height = width * page.height / page.width;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white54),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (bytes.value case final d?)
            Positioned.fill(child: Image.memory(d, gaplessPlayback: true)),
          Positioned(
            left: view.left.clamp(0, 1) * width,
            top: view.top.clamp(0, 1) * height,
            width: (view.width.clamp(0, 1) as double) * width,
            height: (view.height.clamp(0, 1) as double) * height,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 1.5),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(DiagnosticsProperty<Rect>("view", view));
  }
}

/// Thumbnails of the chat's photos; the current one is outlined.
class _Strip extends StatelessWidget {
  const new({
    required this.session,
    required this.items,
    required this.current,
    required this.onPick,
  });
  final LoomSession session;
  final List<Event> items;
  final int current;
  final ValueChanged<int> onPick;

  @override
  Widget build(BuildContext c) => SizedBox(
    height: 48,
    child: Center(
      child: ListView.separated(
        shrinkWrap: true,
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 4),
        itemBuilder: (c, i) {
          final m = items[i].media!;
          // A video without a poster gets a play mark, not broken bytes.
          if (_isVideo(m) && m.thumbnail == null) {
            return GestureDetector(
              onTap: () => onPick(i),
              child: Container(
                width: i == current ? 48 : 40,
                height: 48,
                decoration: BoxDecoration(
                  color: Colors.white12,
                  borderRadius: BorderRadius.circular(6),
                  border: i == current
                      ? Border.all(color: Colors.white, width: 2)
                      : null,
                ),
                child: const Icon(
                  Symbols.play_arrow_rounded,
                  color: Colors.white,
                ),
              ),
            );
          }
          return GestureDetector(
            onTap: () => onPick(i),
            child: Container(
              width: i == current ? 48 : 40,
              height: 48,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(6),
                border: i == current
                    ? Border.all(color: Colors.white, width: 2)
                    : null,
              ),
              clipBehavior: Clip.antiAlias,
              child: Consumer(
                builder: (_, ref, _) => switch (ref.watch(
                  mediaBytesProvider(
                    session,
                    m.thumbnail ?? m.source,
                    width: m.thumbnail == null ? 96 : null,
                    height: m.thumbnail == null ? 96 : null,
                  ),
                )) {
                  AsyncData(:final value) => Image.memory(
                    value,
                    fit: BoxFit.cover,
                  ),
                  _ => const ColoredBox(color: Colors.white12),
                },
              ),
            ),
          );
        },
      ),
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(IterableProperty<Event>("items", items))
      ..add(IntProperty("current", current))
      ..add(ObjectFlagProperty<ValueChanged<int>>.has("onPick", onPick));
  }
}

/// The reaction-bar pill on black.
class _Pill extends StatelessWidget {
  const new({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext c) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: const Color(0xff282a2f),
      borderRadius: BorderRadius.circular(28),
    ),
    child: child,
  );
}

bool _isVideo(MediaInfo m) => (m.mimetype ?? "").startsWith("video/");

/// 0:42, 12:05, 1:02:09.
String _length(Duration d) {
  String two(int n) => n.toString().padLeft(2, "0");
  final m = d.inMinutes.remainder(60);
  final s = two(d.inSeconds.remainder(60));
  return d.inHours > 0 ? "${d.inHours}:${two(m)}:$s" : "$m:$s";
}

/// A video page (lightbox2, Video): the core downloads and decrypts the
/// file, then it plays in the same viewer.
class _Video extends HookConsumerWidget {
  const new({
    required this.session,
    required this.media,
    required this.bottom,
    super.key,
  });
  final LoomSession session;
  final MediaInfo media;
  final double bottom;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final bytes = ref.watch(mediaBytesProvider(session, media.source));
    if (bytes.value case final data?) {
      return _Player(bytes: data, media: media, bottom: bottom);
    }
    return Center(
      child: bytes.hasError
          ? Text(
              "Could not load this video.",
              style: type(14, FontWeight.w400, Colors.white),
            )
          : const CircularProgressIndicator(color: Colors.white),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(DoubleProperty("bottom", bottom));
  }
}

/// Starts muted and playing; tap pauses. An accent scrubber with times,
/// then small pills for sound and speed. Captions and picture-in-picture
/// stay greyed out until Loom has a source for them.
class _Player extends HookWidget {
  const new({required this.bytes, required this.media, required this.bottom});
  final Uint8List bytes;
  final MediaInfo media;
  final double bottom;

  static const _speeds = [1.0, 1.5, 2.0, 0.5];

  @override
  Widget build(BuildContext c) {
    // A new video gets a new player; the effect below disposes the old one.
    final player = useMemoized(
      () =>
          videoFromBytes(bytes, media.mimetype ?? "video/mp4", media.filename),
      [bytes, media],
    );
    final ctrl = player.$1;
    useEffect(() {
      unawaited(
        ctrl.initialize().then((_) async {
          await ctrl.setVolume(0);
          await ctrl.play();
        }),
      );
      return () {
        unawaited(ctrl.dispose());
        player.$2();
      };
    }, [player, ctrl]);
    final v = useValueListenable(ctrl);
    final cs = Theme.of(c).colorScheme;
    const white = Colors.white;
    final total = v.duration.inMilliseconds;
    final at = math.min(math.max(v.position.inMilliseconds, 0), total);
    void toggle() => unawaited(v.isPlaying ? ctrl.pause() : ctrl.play());
    Widget pill(IconData icon, String label, VoidCallback? onTap) => Material(
      color: const Color(0xff282a2f),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              Icon(
                icon,
                size: 16,
                color: onTap == null ? Colors.white38 : white,
              ),
              Text(
                label,
                style: type(
                  13,
                  FontWeight.w500,
                  onTap == null ? Colors.white38 : white,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: 64, bottom: bottom),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: GestureDetector(
                onTap: toggle,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    AspectRatio(
                      aspectRatio: v.isInitialized ? v.aspectRatio : 16 / 9,
                      child: VideoPlayer(ctrl),
                    ),
                    if (v.isInitialized)
                      AnimatedOpacity(
                        opacity: v.isPlaying ? 0 : 1,
                        duration: c.motion,
                        child: Container(
                          width: 56,
                          height: 56,
                          decoration: const BoxDecoration(
                            color: Color(0x99000000),
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            v.isPlaying
                                ? Symbols.pause_rounded
                                : Symbols.play_arrow_rounded,
                            color: white,
                            size: 32,
                          ),
                        ),
                      )
                    else
                      const CircularProgressIndicator(color: white),
                  ],
                ),
              ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  Text(
                    _length(Duration(milliseconds: at)),
                    style: type(12, FontWeight.w400, white),
                  ),
                  Expanded(
                    child: Slider(
                      value: total > 0 ? at / total : 0,
                      activeColor: cs.primary,
                      inactiveColor: Colors.white24,
                      thumbColor: cs.primary,
                      onChanged: total > 0
                          ? (f) => unawaited(
                              ctrl.seekTo(
                                Duration(milliseconds: (f * total).round()),
                              ),
                            )
                          : null,
                    ),
                  ),
                  Text(
                    _length(v.duration),
                    style: type(12, FontWeight.w400, white),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              pill(
                v.volume == 0
                    ? Symbols.volume_off_rounded
                    : Symbols.volume_up_rounded,
                v.volume == 0 ? "Muted" : "Sound",
                () => unawaited(ctrl.setVolume(v.volume == 0 ? 1 : 0)),
              ),
              pill(
                Symbols.speed_rounded,
                "${v.playbackSpeed.toString().replaceAll(RegExp(r"\.0$"), "")}×",
                () => unawaited(
                  ctrl.setPlaybackSpeed(
                    _speeds[(_speeds.indexOf(v.playbackSpeed) + 1) %
                        _speeds.length],
                  ),
                ),
              ),
              pill(Symbols.closed_caption_rounded, "CC", null),
              pill(Symbols.picture_in_picture_alt_rounded, "PiP", null),
            ],
          ),
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Uint8List>("bytes", bytes))
      ..add(DiagnosticsProperty<MediaInfo>("media", media))
      ..add(DoubleProperty("bottom", bottom));
  }
}
