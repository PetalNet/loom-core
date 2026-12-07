// The link card under a message with a web link (#172, Parker's playground
// revision 6): an M3 filled card tinted from the preview image, the image at
// 1.91:1, the page title, and a source row with a mini thumbnail, the domain
// and the path. The preview comes from the preview service, never the device.
import "dart:async";

import "package:flutter_hooks/flutter_hooks.dart";
import "package:url_launcher/url_launcher.dart";

import "style.dart";

/// [bubble] with the card for [uri] under it once the preview loads. A
/// message that is only the link becomes just the card; without a preview
/// the bubble's own tappable link stays.
class LinkCard extends HookWidget {
  const new({
    required this.session,
    required this.uri,
    required this.whole,
    required this.own,
    required this.bubble,
    super.key,
  });
  final LoomSession session;
  final Uri uri;
  final bool whole;
  final bool own;
  final Widget bubble;

  static const width = 316.0;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<Uri>("uri", uri))
      ..add(FlagProperty("whole", value: whole, ifTrue: "whole"))
      ..add(FlagProperty("own", value: own, ifTrue: "own"));
  }

  @override
  Widget build(BuildContext c) {
    final dark = Theme.of(c).brightness == Brightness.dark;
    final loaded = useMemoized(() async {
      final preview = await session.linkPreview(url: uri.toString());
      if (preview == null) return null;
      var image = preview.image;
      ColorScheme? tint;
      if (image != null) {
        try {
          tint = await ColorScheme.fromImageProvider(
            provider: MemoryImage(image),
            brightness: dark ? Brightness.dark : Brightness.light,
          );
        } on Object {
          // Not an image Flutter can decode.
          image = null;
        }
      }
      if (image == null && preview.title == null) return null;
      return (preview: preview, image: image, tint: tint);
    }, [session, uri, dark]);
    // The bubble alone until it loads: its link is already tappable.
    final data = useFuture(loaded).data;
    if (data == null) return bubble;
    final scheme = data.tint ?? Theme.of(c).colorScheme;
    final on = scheme.onSecondaryContainer;
    final muted = scheme.onSurfaceVariant;
    // Where the link ends up, without trackers; the card opens that too.
    final target = data.preview.url;
    final domain = target.host.replaceFirst(RegExp(r"^www\."), "");
    final path =
        "${target.path == "/" ? "" : target.path}"
        "${target.hasQuery ? "?${target.query}" : ""}";
    final card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: width),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => unawaited(
            launchUrl(target, mode: LaunchMode.externalApplication),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (data.image case final image?)
                AspectRatio(
                  aspectRatio: 1.91,
                  child: Image.memory(image, fit: BoxFit.cover),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  spacing: 6,
                  children: [
                    if (data.preview.title case final title?)
                      Text(
                        title,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: type(
                          16,
                          FontWeight.w500,
                          on,
                        ).copyWith(height: 24 / 16, letterSpacing: .15),
                      ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Row(
                        spacing: 8,
                        children: [
                          if (data.image case final image?)
                            ClipRRect(
                              borderRadius: BorderRadius.circular(4),
                              child: Image.memory(
                                image,
                                width: 20,
                                height: 20,
                                fit: BoxFit.cover,
                              ),
                            )
                          else
                            Icon(Symbols.link_rounded, size: 20, color: muted),
                          Expanded(
                            child: Text.rich(
                              TextSpan(
                                children: [
                                  TextSpan(
                                    text: domain,
                                    style: type(
                                      14,
                                      FontWeight.w500,
                                      on,
                                    ).copyWith(letterSpacing: .1),
                                  ),
                                  TextSpan(
                                    text: path,
                                    style: type(14, FontWeight.w400, muted),
                                  ),
                                ],
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (whole) return card;
    return Column(
      crossAxisAlignment: own
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: 2,
      children: [bubble, card],
    );
  }
}
