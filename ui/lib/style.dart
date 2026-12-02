import 'dart:math' as math;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'loom.dart';

export 'package:lucide_icons_flutter/lucide_icons.dart';
export 'package:material_ui/material_ui.dart';

export 'loom.dart';

const blue = Color(0xff275fe1);
bool dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color muted(BuildContext c) =>
    dark(c) ? const Color(0xffabb1b6) : const Color(0xff545c63);
Color plate(BuildContext c) =>
    dark(c) ? const Color(0xff202428) : const Color(0xffe9ecee);
ThemeData theme(bool night) {
  final bg = night ? const Color(0xff101315) : const Color(0xfffafaf8);
  final scheme = ColorScheme.fromSeed(
    seedColor: blue,
    brightness: night ? Brightness.dark : Brightness.light,
  ).copyWith(surface: bg, primary: night ? const Color(0xffa7c1ff) : blue);
  return ThemeData(
    colorScheme: scheme,
    fontFamily: 'Geist',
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
        borderRadius: BorderRadius.all(Radius.circular(4)),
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
Future<T?> go<T>(BuildContext c, Widget page) =>
    Navigator.of(c).push<T>(MaterialPageRoute(builder: (_) => page));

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
          Text(detail!, style: type(12, FontWeight.w500, muted(c))),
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
  const Mark(this.net, {this.size = 20, super.key});
  @override
  Widget build(BuildContext c) => Semantics(
    label: net.label,
    image: true,
    child: Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: dye(net),
        borderRadius: BorderRadius.circular(5),
      ),
      child: net == Network.matrix
          ? Text('[m]', style: type(size * .49, FontWeight.w700, ink(net)))
          : SvgPicture.asset(
              'assets/${net == Network.chat ? 'googlechat' : 'discord'}.svg',
              width: size * .64,
              height: size * .64,
              colorFilter: ColorFilter.mode(ink(net), BlendMode.srcIn),
            ),
    ),
  );
}

/// A small two-ink print, like a swatch of fabric. Stable per contact and offline.
class Print extends CustomPainter {
  final int motif;
  final Color paper, ink;
  Print(this.motif, this.paper, this.ink);
  @override
  void paint(Canvas c, Size size) {
    c.save();
    c.scale(size.width / 64, size.height / 64);
    c.clipRect(const Rect.fromLTWH(0, 0, 64, 64));
    c.drawColor(paper, BlendMode.src);
    final p = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    switch (motif % 4) {
      case 0:
        for (var i = 0; i < 13; i++) {
          final x = i * 7.0 - 24;
          c.drawPath(
            Path()
              ..moveTo(x, -5)
              ..cubicTo(x + 28, 22, x - 24, 40, x + 6, 70),
            p,
          );
        }
        break;
      case 1:
        for (var i = 1; i < 15; i++) {
          c.drawCircle(const Offset(7, 49), i * 5, p);
        }
        break;
      case 2:
        for (var i = -6; i < 10; i++) {
          final y = i * 7.0;
          c.drawPath(
            Path()
              ..moveTo(-2, y)
              ..lineTo(30, y + 30)
              ..lineTo(67, y - 7),
            p,
          );
        }
        break;
      default:
        for (var i = 0; i < 8; i++) {
          for (var j = 0; j < 8; j++) {
            final r = Rect.fromLTWH(i * 11.0 - 11, j * 11.0 - 11, 22, 22);
            c.drawArc(r, (i + j) % 2 == 0 ? 0 : math.pi, math.pi / 2, false, p);
          }
        }
    }
    c.restore();
  }

  @override
  bool shouldRepaint(Print old) =>
      motif != old.motif || ink != old.ink || paper != old.paper;
}

const palettes = [
  (0xffbb6654, 0xffffd9bc),
  (0xff564a78, 0xffd5c8ef),
  (0xff375a66, 0xffb8dae0),
  (0xff655432, 0xffe7ce92),
  (0xff6b4d65, 0xffe3c3d7),
  (0xff3e6152, 0xffc0d6aa),
];

class Avatar extends StatelessWidget {
  final Contact p;
  final double size;
  final bool badges;
  const Avatar(this.p, {this.size = 48, this.badges = true, super.key});
  @override
  Widget build(BuildContext c) {
    final id = [
      'ines',
      'milo',
      'theo',
      'studio',
      'june',
      'sage',
      'dispatch',
      'rowan',
      'alex',
    ].indexOf(p.id).abs();
    final pair = palettes[id % palettes.length];
    return SizedBox(
      width: size + 4,
      height: size + 4,
      child: Stack(
        children: [
          ClipOval(
            child: CustomPaint(
              size: Size.square(size),
              painter: Print(id, Color(pair.$1), Color(pair.$2)),
            ),
          ),
          if (badges)
            Positioned(
              bottom: 0,
              right: 0,
              child: Row(
                children: p.routes.reversed
                    .map(
                      (r) => Padding(
                        padding: const EdgeInsets.only(left: 1),
                        child: Mark(r.network, size: 17),
                      ),
                    )
                    .toList(),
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
