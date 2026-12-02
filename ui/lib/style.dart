import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'loom.dart';

export 'package:lucide_icons_flutter/lucide_icons.dart';
export 'package:material_ui/material_ui.dart';

export 'loom.dart';

const blue = Color(0xff2d6cf6);
const textFamily = 'Schibsted Grotesk';
const figures = TextStyle(
  fontFamily: 'IBM Plex Mono',
  fontWeight: FontWeight.w400,
);
bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color muted(BuildContext c) =>
    dark(c) ? const Color(0xffabb1b6) : const Color(0xff545c63);
Color plate(BuildContext c) =>
    dark(c) ? const Color(0xff202428) : const Color(0xffe9ecee);
ThemeData theme(bool night) {
  final bg = night ? const Color(0xff0a0a0a) : const Color(0xfffafaf8);
  final scheme =
      ColorScheme.fromSeed(
        seedColor: blue,
        brightness: night ? Brightness.dark : Brightness.light,
      ).copyWith(
        surface: bg,
        primary: night ? const Color(0xffe5e7eb) : const Color(0xff27292b),
      );
  return ThemeData(
    colorScheme: scheme,
    fontFamily: textFamily,
    scaffoldBackgroundColor: bg,
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: DividerThemeData(
      color: night ? const Color(0xff2c3034) : const Color(0xffd7dadd),
      thickness: 0.75,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: night ? const Color(0xff202428) : const Color(0xffe9ecee),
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
        scale: Tween(
          begin: .97,
          end: 1.0,
        ).animate(CurvedAnimation(parent: a, curve: Curves.easeOutBack)),
        child: child,
      ),
    ),
  ),
);

class Section extends StatelessWidget {
  final String label;
  final String? detail;
  const Section(this.label, {this.detail, super.key});
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
    child: Row(
      children: [
        Text(label, style: type(13, FontWeight.w600, muted(c))),
        const SizedBox(width: 12),
        const Expanded(child: Divider()),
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

class Mark extends StatelessWidget {
  final Network net;
  final double size;
  final bool active, element;
  const Mark(
    this.net, {
    this.size = 20,
    this.active = true,
    this.element = false,
    super.key,
  });
  @override
  Widget build(BuildContext c) => Semantics(
    label: element ? 'Element' : net.label,
    image: true,
    child: Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? dye(net) : const Color(0xff333638),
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
          active ? ink(net) : const Color(0xffafb3b5),
          BlendMode.srcIn,
        ),
      ),
    ),
  );
}

class Avatar extends StatelessWidget {
  final Contact p;
  final double size;
  final bool badges;
  final String? active;
  const Avatar(
    this.p, {
    this.size = 48,
    this.badges = true,
    this.active,
    super.key,
  });
  @override
  Widget build(BuildContext c) {
    final photo = const {
      'ines': 'chelsea',
      'june': 'camera',
      'studio': 'rocket',
      'sage': 'coffee',
    }[p.id];
    final routes = [
      ...p.routes.where((r) => r.roomId != active).toList().reversed,
      ...p.routes.where((r) => r.roomId == active),
    ];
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
                      'assets/avatars/$photo.jpg',
                      width: size,
                      height: size,
                      fit: BoxFit.cover,
                    )
                  : p.kind == Kind.chats
                  ? Text(
                      p.name
                          .trim()
                          .split(RegExp(r'\s+'))
                          .where((s) => s.isNotEmpty)
                          .take(2)
                          .map((s) => s.characters.first)
                          .join(),
                      style: type(size * .34, FontWeight.w500),
                    )
                  : Icon(
                      p.kind == Kind.channels
                          ? LucideIcons.radio
                          : LucideIcons.bot,
                      size: size * .48,
                    ),
            ),
          ),
          if (badges)
            Positioned(
              bottom: 0,
              right: 0,
              child: SizedBox(
                width: 17 + (routes.length - 1) * 13,
                height: 17,
                child: Stack(
                  children: [
                    for (final (i, r) in routes.indexed)
                      Positioned(
                        left: i * 13,
                        child: Mark(
                          r.network,
                          size: 17,
                          active: r.roomId == active,
                          element: p.id == 'theo',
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
}

class Brand extends StatelessWidget {
  const Brand({super.key});
  @override
  Widget build(BuildContext c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        LucideIcons.audioLines,
        size: 24,
        color: Theme.of(c).colorScheme.primary,
      ),
      const SizedBox(width: 8),
      Text('Loom', style: type(22, FontWeight.w600)),
    ],
  );
}
