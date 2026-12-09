// The link card under a message with a web link (#172, Parker's playground
// revision 6): an M3 filled card tinted from the preview image, the image at
// 1.91:1, the page title, and a source row with the site's icon (else a link
// glyph), the domain and the path. The preview comes from the preview service,
// never the device. When the service removed trackers or the link redirects to
// another site, a shield on the source row opens compact details in place. A
// lookalike site gets an error banner instead of a preview, and opening it
// takes a second tap ("Open anyway").
import "dart:async";
import "dart:ui" as ui;

import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:url_launcher/url_launcher.dart";

import "providers.dart";
import "style.dart";

/// [bubble] with the card for [uri] under it once the preview loads. A
/// message that is only the link becomes just the card; without a preview
/// the bubble's own tappable link stays.
class LinkCard extends HookConsumerWidget {
  const new({
    required this.session,
    required this.uri,
    required this.whole,
    required this.own,
    required this.bubble,
    this.shown,
    super.key,
  });
  final LoomSession session;
  final Uri uri;
  final bool whole;

  /// The domain the message's link text displays, if any.
  final String? shown;
  final bool own;
  final Widget bubble;

  static const width = 316.0;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DiagnosticsProperty<Uri>("uri", uri))
      ..add(StringProperty("shown", shown))
      ..add(FlagProperty("whole", value: whole, ifTrue: "whole"))
      ..add(FlagProperty("own", value: own, ifTrue: "own"));
  }

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final dark = Theme.of(c).brightness == Brightness.dark;
    final open = useState(false);
    final preview = ref
        .watch(linkPreviewProvider(session, uri.toString(), shown: shown))
        .value;
    // The tint follows the theme; the preview itself is fetched once.
    final loaded = useMemoized(() async {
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
      if (image == null && preview.title == null && preview.lookalike == null) {
        return null;
      }
      // An icon the browser or Skia can't decode is no icon.
      var icon = preview.icon;
      if (icon != null) {
        try {
          (await ui.instantiateImageCodec(icon)).dispose();
        } on Object {
          icon = null;
        }
      }
      return (preview: preview, image: image, tint: tint, icon: icon);
    }, [preview, dark]);
    // The bubble alone until it loads: its link is already tappable.
    final data = useFuture(loaded).data;
    if (data == null) return bubble;
    final scheme = data.tint ?? Theme.of(c).colorScheme;
    final on = scheme.onSecondaryContainer;
    final muted = scheme.onSurfaceVariant;
    // Where the link ends up, without trackers; the card opens that too.
    final target = data.preview.url;
    final domain = _site(target);
    final redirected = domain != _site(uri);
    final removed = data.preview.removed;
    final imitates = data.preview.lookalike;
    final flagged = redirected || removed.isNotEmpty || imitates != null;
    final shield = imitates != null ? scheme.error : scheme.primary;
    final path =
        "${target.path == "/" ? "" : target.path}"
        "${target.hasQuery ? "?${target.query}" : ""}";
    final card = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: width),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            InkWell(
              // A lookalike opens only from its details ("Open anyway").
              onTap: imitates != null
                  ? () => open.value = !open.value
                  : () => unawaited(
                      launchUrl(target, mode: LaunchMode.externalApplication),
                    ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (imitates != null)
                    _Warning(
                      text:
                          "Lookalike site. ${redirected ? "The ${_site(uri)} link lands on" : "This link goes to"} "
                          "$domain, which imitates $imitates. No preview was "
                          "loaded.",
                    ),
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
                              // The site's icon, not the preview image
                              // again; the link glyph without one (Eli
                              // 12-09).
                              if (data.icon case final icon?)
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(4),
                                  child: Image.memory(
                                    icon,
                                    width: 20,
                                    height: 20,
                                    fit: BoxFit.contain,
                                  ),
                                )
                              else
                                Icon(
                                  Symbols.link_rounded,
                                  size: 20,
                                  color: muted,
                                ),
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
                              if (flagged)
                                IconButton(
                                  onPressed: () => open.value = !open.value,
                                  tooltip: open.value
                                      ? "Hide link details"
                                      : "Link details",
                                  style: IconButton.styleFrom(
                                    backgroundColor: open.value
                                        ? shield.withValues(alpha: .16)
                                        : null,
                                  ),
                                  icon: Icon(
                                    imitates != null
                                        ? Symbols.shield_rounded
                                        : Symbols.verified_user_rounded,
                                    fill: open.value ? 1 : 0,
                                    color: shield,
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
            if (flagged && open.value)
              Theme(
                data: Theme.of(c).copyWith(colorScheme: scheme),
                child: _Details(
                  sent: uri,
                  target: target,
                  redirected: redirected,
                  removed: removed,
                  lookalike: imitates != null,
                  onClose: () => open.value = false,
                ),
              ),
          ],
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

/// The lookalike banner: an error container above the source row.
class _Warning extends StatelessWidget {
  const new({required this.text});
  final String text;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties.add(StringProperty("text", text));
  }

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    return ColoredBox(
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 12,
          children: [
            Icon(
              Symbols.warning_rounded,
              size: 20,
              fill: 1,
              color: scheme.onErrorContainer,
            ),
            Expanded(
              child: Text(
                text,
                style: type(
                  14,
                  FontWeight.w400,
                  scheme.onErrorContainer,
                ).copyWith(height: 20 / 14),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String _site(Uri u) => u.host.replaceFirst(RegExp(r"^www\."), "");

/// Why each tracker is removed, for the REMOVED row's tooltip.
const _why = {
  "utm_": "campaign tracking",
  "fbclid": "Facebook click ID",
  "gclid": "Google Ads click ID",
  "igsh": "Instagram share tracking",
  "si": "share tracking",
  "ref_src": "referral tracking",
  "mc_eid": "Mailchimp subscriber ID",
};

/// The shield's details: the redirect (SENT, REALLY GOES TO), the removed
/// trackers, who checked the link, and how to open it.
class _Details extends StatelessWidget {
  const new({
    required this.sent,
    required this.target,
    required this.redirected,
    required this.removed,
    required this.lookalike,
    required this.onClose,
  });
  final Uri sent;
  final Uri target;
  final bool redirected;
  final List<String> removed;
  final bool lookalike;

  /// Collapses the details: "Don't open" on a lookalike.
  final VoidCallback onClose;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<Uri>("sent", sent))
      ..add(DiagnosticsProperty<Uri>("target", target))
      ..add(FlagProperty("redirected", value: redirected, ifTrue: "redirected"))
      ..add(IterableProperty<String>("removed", removed))
      ..add(FlagProperty("lookalike", value: lookalike, ifTrue: "lookalike"))
      ..add(ObjectFlagProperty<VoidCallback>.has("onClose", onClose));
  }

  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final on = scheme.onSecondaryContainer;
    final muted = scheme.onSurfaceVariant;
    Widget row(IconData icon, String label, String value, {String? why}) {
      final body = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: [
          Icon(icon, size: 18, color: muted),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: type(
                    12,
                    FontWeight.w500,
                    muted,
                  ).copyWith(letterSpacing: .5),
                ),
                Text(
                  value,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: type(13, FontWeight.w400, on),
                ),
              ],
            ),
          ),
        ],
      );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: why == null ? body : Tooltip(message: why, child: body),
      );
    }

    String reason(String name) =>
        "$name: ${_why[name] ?? _why[name.startsWith("utm_") ? "utm_" : ""] ?? "tracking"}";
    // Both actions fit one row of the 316 dp card, as in the mock.
    const button = (
      minimumSize: Size(0, 36),
      padding: EdgeInsets.symmetric(horizontal: 16),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Divider(height: 1, thickness: 1, color: on.withValues(alpha: .16)),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 7, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (redirected) ...[
                row(Symbols.link_rounded, "SENT", "$sent"),
                row(Symbols.arrow_forward_rounded, "REALLY GOES TO", "$target"),
              ],
              if (removed.isNotEmpty)
                row(
                  Symbols.delete_rounded,
                  "REMOVED",
                  removed.join(", "),
                  why: removed.map(reason).join("\n"),
                ),
              Padding(
                padding: const EdgeInsets.only(top: 5, bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 6,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(Symbols.lock_rounded, size: 14, color: muted),
                    ),
                    Expanded(
                      child: Text(
                        redirected
                            ? "Redirect checked by the preview server, not "
                                  "your device."
                            : lookalike
                            ? "Checked by the preview server, not your device."
                            : "Cleaned by the preview server. Nothing "
                                  "fetched by your device.",
                        style: type(12, FontWeight.w400, muted),
                      ),
                    ),
                  ],
                ),
              ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: lookalike
                    ? [
                        TextButton(
                          style: TextButton.styleFrom(
                            minimumSize: button.minimumSize,
                            padding: button.padding,
                            tapTargetSize: button.tapTargetSize,
                            foregroundColor: on,
                          ),
                          onPressed: () => unawaited(
                            launchUrl(
                              target,
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                          child: const Text("Open anyway"),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: button.minimumSize,
                            padding: button.padding,
                            tapTargetSize: button.tapTargetSize,
                            backgroundColor: scheme.error,
                            foregroundColor: scheme.onError,
                          ),
                          onPressed: onClose,
                          child: const Text("Don't open"),
                        ),
                      ]
                    : [
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            minimumSize: button.minimumSize,
                            padding: button.padding,
                            tapTargetSize: button.tapTargetSize,
                          ),
                          onPressed: () => unawaited(
                            launchUrl(
                              sent,
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                          child: const Text("Open original"),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: button.minimumSize,
                            padding: button.padding,
                            tapTargetSize: button.tapTargetSize,
                          ),
                          onPressed: () => unawaited(
                            launchUrl(
                              target,
                              mode: LaunchMode.externalApplication,
                            ),
                          ),
                          child: Text(
                            removed.isEmpty ? "Open link" : "Open clean link",
                          ),
                        ),
                      ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}
