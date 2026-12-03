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
const _sheet = Color(0xff18181a);
const _tile = Color(0xff26262a);
const chipIdle = Color(0xff1d1d1f);
const chipPaper = Color(0xfff2f2f2);
const chipInk = Color(0xff111111);
const textFamily = "Schibsted Grotesk";
const figures = TextStyle(
  fontFamily: textFamily,
  fontFeatures: [FontFeature.tabularFigures()],
);
bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color muted(BuildContext c) =>
    dark(c) ? const Color(0xffa8a8a8) : const Color(0xff545c63);
Color plate(BuildContext c) => dark(c) ? _tile : const Color(0xffe9ecee);
ThemeData theme({required bool night}) {
  final bg = night ? const Color(0xff0a0a0a) : const Color(0xfffafaf8);
  final scheme = night
      ? ColorScheme.dark(
          primary: chipPaper,
          onPrimary: chipInk,
          secondary: chipPaper,
          onSecondary: chipInk,
          secondaryContainer: const Color(0xff26324a),
          onSecondaryContainer: chipPaper,
          surface: bg,
          onSurface: chipPaper,
          onSurfaceVariant: const Color(0xffa8a8a8),
          surfaceContainerLowest: bg,
          surfaceContainerLow: _sheet,
          surfaceContainer: _sheet,
          surfaceContainerHigh: _tile,
          surfaceContainerHighest: _tile,
          surfaceTint: Colors.transparent,
        )
      : ColorScheme.fromSeed(seedColor: blue)
            .copyWith(surface: bg, primary: const Color(0xff27292b));
  return ThemeData(
    colorScheme: scheme,
    fontFamily: textFamily,
    scaffoldBackgroundColor: bg,
    applyElevationOverlayColor: false,
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: night ? _sheet : null,
      modalBackgroundColor: night ? _sheet : null,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalElevation: 0,
    ),
    chipTheme: ChipThemeData(
      backgroundColor: night ? chipIdle : null,
      selectedColor: night ? chipPaper : null,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      pressElevation: 0,
      labelStyle: night
          ? TextStyle(
              color: WidgetStateColor.resolveWith(
                (states) =>
                    states.contains(WidgetState.selected) ? chipInk : chipPaper,
              ),
            )
          : null,
    ),
    cardTheme: CardThemeData(
      color: night ? _tile : null,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: night ? _tile : const Color(0xffe9ecee),
      border: const OutlineInputBorder(
        borderSide: BorderSide.none,
        borderRadius: BorderRadius.all(Radius.circular(2)),
      ),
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

Color ink(Network n) => switch (n) {
  Network.discord => const Color(0xffc3bcff),
  Network.chat => const Color(0xff9de3bf),
  Network.matrix => const Color(0xffe3e6eb),
};
Color dye(Network n) => switch (n) {
  Network.discord => const Color(0xff413a67),
  Network.chat => const Color(0xff234636),
  Network.matrix => const Color(0xff363a40),
};

class Mark extends ConsumerWidget {
  const new(
    this.net, {
    this.size = 20,
    this.active = true,
    this.element = false,
    super.key,
  });
  final Network net;
  final double size;
  final bool active;
  final bool element;
  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final coloured =
        active &&
        ref.watch(networkOptionsProvider(net)).contains(NetworkOption.colour);
    return Semantics(
      label: element ? "Element" : net.label,
      image: true,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: coloured ? dye(net) : const Color(0xff333638),
          borderRadius: BorderRadius.circular(3),
        ),
        child: SvgPicture.asset(
          'assets/${element
              ? 'element'
              : net == Network.chat
              ? 'googlechat'
              : net.name}.svg',
          width: size * .64,
          height: size * .64,
          colorFilter: ColorFilter.mode(
            coloured ? ink(net) : const Color(0xffc5c9cc),
            BlendMode.srcIn,
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(EnumProperty<Network>("net", net))
      ..add(DoubleProperty("size", size))
      ..add(DiagnosticsProperty<bool>("active", active))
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
    final ring = routes.length > 1 ? 2.0 : 0.0;
    const step = 14.0;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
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
              bottom: 0,
              right: 0,
              child: SizedBox(
                width: 17 + 2 * ring + (routes.length - 1) * step,
                height: 17 + 2 * ring + (routes.length - 1) * 2,
                child: Stack(
                  children: [
                    for (final (i, r) in routes.indexed)
                      Positioned(
                        left: i * step,
                        top: i * 2,
                        child: Container(
                          padding: EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: Theme.of(c).scaffoldBackgroundColor,
                            borderRadius: BorderRadius.circular(3 + ring),
                          ),
                          child: Mark(
                            r.network,
                            size: 17,
                            active: r.roomId == active,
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
