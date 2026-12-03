import "package:flutter/foundation.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "loom.dart";
import "providers.dart";

export "package:flutter/foundation.dart"
    show
        DiagnosticPropertiesBuilder,
        DiagnosticsProperty,
        DoubleProperty,
        EnumProperty,
        FlagProperty,
        IntProperty,
        IterableProperty,
        ObjectFlagProperty,
        StringProperty,
        defaultTargetPlatform,
        kIsWeb;
export "package:material_symbols_icons/symbols.dart";
export "package:material_ui/material_ui.dart";

export "loom.dart";

const blue = Color(0xff2d6cf6);
const chipIdle = Color(0xff1d1d1f);
const chipPaper = Color(0xfff2f2f2);
const chipInk = Color(0xff111111);
const textFamily = "Schibsted Grotesk";
const figures = TextStyle(
  fontFamily: textFamily,
  fontFeatures: [FontFeature.tabularFigures()],
);
bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color muted(BuildContext c) => Theme.of(c).colorScheme.onSurfaceVariant;
Color plate(BuildContext c) => Theme.of(c).colorScheme.surfaceContainer;

/// The Material theme of the locked mocks (Parker 12-02 20:06 and 00:56: M3
/// roles, not hand-picked colours). Dark is the mocks' tonal scheme from the
/// Loom blue seed; light is the same seed's M3 light scheme.
const _seed = Color(0xff415f91);
const _night = ColorScheme(
  brightness: Brightness.dark,
  primary: Color(0xffadc6ff),
  onPrimary: Color(0xff002e69),
  primaryContainer: Color(0xff284777),
  onPrimaryContainer: Color(0xffd9e2ff),
  secondary: Color(0xffbec6dc),
  onSecondary: Color(0xff283141),
  secondaryContainer: Color(0xff2b3a5c),
  onSecondaryContainer: Color(0xffd9e2ff),
  tertiary: Color(0xffddbce0),
  onTertiary: Color(0xff3f2844),
  error: Color(0xffffb4ab),
  onError: Color(0xff690005),
  errorContainer: Color(0xff93000a),
  onErrorContainer: Color(0xffffdad6),
  surface: Color(0xff111318),
  onSurface: Color(0xffe2e2e9),
  onSurfaceVariant: Color(0xffc4c6cf),
  surfaceContainerLowest: Color(0xff0c0e13),
  surfaceContainerLow: Color(0xff191c20),
  surfaceContainer: Color(0xff1d2024),
  surfaceContainerHigh: Color(0xff282a2f),
  surfaceContainerHighest: Color(0xff33353a),
  outline: Color(0xff8e9099),
  outlineVariant: Color(0xff44474e),
  inverseSurface: Color(0xffe2e2e9),
  onInverseSurface: Color(0xff2e3036),
  inversePrimary: Color(0xff415f91),
);
ThemeData theme({required bool night}) {
  final scheme = night ? _night : ColorScheme.fromSeed(seedColor: _seed);
  return ThemeData(
    colorScheme: scheme,
    fontFamily: textFamily,
    scaffoldBackgroundColor: scheme.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
    ),
  );
}

TextStyle type(
  double size, [
  FontWeight weight = FontWeight.w400,
  Color? color,
]) => TextStyle(fontSize: size, fontWeight: weight, color: color, height: 1.24);
String clock(DateTime t) =>
    '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')}';
Duration motion(BuildContext c) => MediaQuery.disableAnimationsOf(c)
    ? Duration.zero
    : const Duration(milliseconds: 180);
Future<T?> go<T>(BuildContext c, Widget page) => Navigator.of(c).push<T>(
  PageRouteBuilder<T>(
    transitionDuration: MediaQuery.disableAnimationsOf(c)
        ? Duration.zero
        : const Duration(milliseconds: 220),
    reverseTransitionDuration: motion(c),
    pageBuilder: (_, _, _) => page,
    transitionsBuilder: (_, a, _, child) => FadeTransition(
      opacity: CurvedAnimation(parent: a, curve: Curves.fastOutSlowIn),
      child: ScaleTransition(
        scale: Tween<double>(
          begin: .97,
          end: 1,
        ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutBack)),
        child: child,
      ),
    ),
  ),
);

class Section extends StatelessWidget {
  const new(this.label, {this.detail, super.key});
  final String label;
  final String? detail;
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
    child: Row(
      children: [
        Text(label, style: type(13, FontWeight.w600, muted(c))),
        const SizedBox(width: 12),
        const Spacer(),
        if (detail != null) ...[
          const SizedBox(width: 12),
          Text(
            detail!,
            style: type(12, FontWeight.w400, muted(c)).merge(figures),
          ),
        ],
      ],
    ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("label", label))
      ..add(StringProperty("detail", detail));
  }
}

/// The network's brand colour, used only for its name in the composer label
/// (D4, locked 12-02 23:58); everything else uses ColorScheme roles.
Color ink(Network n) => switch (n) {
  Network.matrix => const Color(0xffe2e2e9),
  Network.chat => const Color(0xff34a853),
  Network.discord => const Color(0xff8c9eff),
  Network.instagram => const Color(0xffe1306c),
  Network.voice => const Color(0xff34a853),
  Network.bridge => const Color(0xffc4c6cf),
};

/// A network badge: the real app icon in Beeper's rounded-square style
/// (locked 12-02 18:52 to 18:57; icons from the design lab set, NAS
/// loom/icons). Google Voice has no mark in the set yet, so it uses Google
/// Messages'; unknown bridges use the generic bridge mark.
class Mark extends StatelessWidget {
  const new(this.net, {this.size = 20, this.element = false, super.key});
  final Network net;
  final double size;
  final bool element;
  @override
  Widget build(BuildContext c) => Semantics(
    label: element ? "Element" : net.label,
    image: true,
    child: element
        ? SvgPicture.asset("assets/element.svg", width: size, height: size)
        : SvgPicture.asset(
            "assets/badges/${switch (net) {
              Network.matrix => "matrix",
              Network.chat => "google-chat",
              Network.discord => "discord",
              Network.instagram => "instagram",
              Network.voice => "google-messages",
              Network.bridge => "generic-matrix-bridge",
            }}.svg",
            width: size,
            height: size,
          ),
  );

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(EnumProperty<Network>("net", net))
      ..add(DoubleProperty("size", size))
      ..add(DiagnosticsProperty<bool>("element", element));
  }
}

class Avatar extends ConsumerWidget {
  const new(
    this.p, {
    this.size = 48,
    this.badges = true,
    this.active,
    super.key,
  });
  final Contact p;
  final double size;
  final bool badges;
  final String? active;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final photo = const {
      "ines": "chelsea",
      "milo": "deep-field",
      "theo": "meadow",
      "june": "camera",
      "studio": "rocket",
      "sage": "coffee",
      "iris": "rocket",
      "darkroom": "camera",
      "weekenders": "meadow",
      "printroom": "coffee",
      "gear": "chelsea",
      "screenings": "deep-field",
    }[p.id];
    final routes =
        [
              ...p.routes.where((r) => r.roomId != active).toList().reversed,
              ...p.routes.where((r) => r.roomId == active),
            ]
            .where(
              (r) => ref
                  .watch(networkOptionsProvider(r.network))
                  .contains(NetworkOption.icon),
            )
            .toList();
    // Mock geometry: a 16 dp badge on 40 dp avatars, 20 dp on 64 dp pins,
    // 3 dp past the corner, cut out of the avatar by a 2 dp surface ring;
    // more networks fan out to the left.
    final mark = size >= 56 ? 20.0 : 16.0;
    const ring = 2.0;
    final step = mark * .75;
    final bg = Theme.of(c).scaffoldBackgroundColor;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          ClipOval(
            child: Container(
              width: size,
              height: size,
              color: plate(c),
              alignment: Alignment.center,
              child: photo != null
                  ? Image.asset(
                      "assets/avatars/$photo.jpg",
                      width: size,
                      height: size,
                      fit: BoxFit.cover,
                    )
                  : p.kind == Kind.chats
                  ? Text(
                      p.name
                          .trim()
                          .split(RegExp(r"\s+"))
                          .where((s) => s.isNotEmpty)
                          .take(2)
                          .map((s) => s.characters.first)
                          .join(),
                      style: type(size * .34, FontWeight.w500),
                    )
                  : Icon(
                      p.kind == Kind.channels
                          ? Symbols.radio_rounded
                          : switch (p.id) {
                              "weather" => Symbols.wb_sunny_rounded,
                              "calendar" => Symbols.calendar_month_rounded,
                              "relay" => Symbols.hub_rounded,
                              "marquee" => Symbols.movie_rounded,
                              "courier" => Symbols.local_shipping_rounded,
                              "dispatch" => Symbols.newspaper_rounded,
                              _ => Symbols.smart_toy_rounded,
                            },
                      size: size * .48,
                    ),
            ),
          ),
          if (badges && routes.isNotEmpty)
            Positioned(
              bottom: -3 - ring,
              right: -3 - ring,
              child: SizedBox(
                width: mark + 2 * ring + (routes.length - 1) * step,
                height: mark + 2 * ring,
                child: Stack(
                  children: [
                    for (final (i, r) in routes.indexed)
                      Positioned(
                        right: (routes.length - 1 - i) * step,
                        top: 0,
                        child: Container(
                          padding: const EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(
                              mark * .35 + ring,
                            ),
                          ),
                          child: Mark(
                            r.network,
                            size: mark,
                            element: p.id == "theo",
                          ),
                        ),
                      ),
                  ],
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
      ..add(DiagnosticsProperty<Contact>("p", p))
      ..add(DoubleProperty("size", size))
      ..add(DiagnosticsProperty<bool>("badges", badges))
      ..add(StringProperty("active", active));
  }
}

class Brand extends StatelessWidget {
  const new({super.key});
  @override
  Widget build(BuildContext c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        Symbols.graphic_eq_rounded,
        size: 24,
        color: Theme.of(c).colorScheme.primary,
      ),
      const SizedBox(width: 8),
      Text("Loom", style: type(22, FontWeight.w600)),
    ],
  );
}
