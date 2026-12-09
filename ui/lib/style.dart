import "dart:async";

import "package:flutter/foundation.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "loom.dart";
import "photo.dart";
import "providers.dart";
import "splash.dart";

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
// Bundled Noto Color Emoji subset for quick reactions; other emoji use the
// renderer or platform's color emoji fallback.
const emojiFamily = "Loom Reaction Emoji";
const figures = TextStyle(
  fontFamily: textFamily,
  fontFeatures: [FontFeature.tabularFigures()],
);
/// M3's expanded width class: from here on the inbox and the conversation sit
/// side by side. Narrower windows (phones, or a desktop browser resized narrow
/// for testing) get the phone UI.
const wide = 840.0;

/// Theme and layout facts read from a context, such as `c.muted`.
extension LoomContext on BuildContext {
  bool get dark => Theme.of(this).brightness == Brightness.dark;
  Color get muted => Theme.of(this).colorScheme.onSurfaceVariant;
  Color get plate => Theme.of(this).colorScheme.surfaceContainer;

  /// A desktop-like screen with a pointer that hovers: not a phone or tablet
  /// (on the web, defaultTargetPlatform is the browser's OS), and not a
  /// phone-width window.
  bool get canHover =>
      defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS &&
      MediaQuery.sizeOf(this).width >= 600;

  Duration get motion => MediaQuery.disableAnimationsOf(this)
      ? Duration.zero
      : const Duration(milliseconds: 180);

  /// At least [wide]: the inbox and the conversation side by side.
  bool get isWide => MediaQuery.sizeOf(this).width >= wide;

  /// Pushes [page] with Loom's fade-and-scale route.
  Future<T?> openPage<T>(Widget page) => Navigator.of(this).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: MediaQuery.disableAnimationsOf(this)
          ? Duration.zero
          : const Duration(milliseconds: 220),
      reverseTransitionDuration: motion,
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
}

// Until #291 lands, conversation.dart and message_parts.dart still call these
// forms; #296 step 10.1 to 10.5 removes them, one box each.
Color muted(BuildContext c) => c.muted;
Color plate(BuildContext c) => c.plate;
bool canHover(BuildContext c) => c.canHover;
Duration motion(BuildContext c) => c.motion;
Future<T?> go<T>(BuildContext c, Widget page) => c.openPage<T>(page);

/// A person's colour for their name, quotes and reactions.
const _nameHues = [
  Color(0xff8ab4f8),
  Color(0xfff6ad7b),
  Color(0xff81c995),
  Color(0xffc58af9),
  Color(0xfffdd663),
  Color(0xff78d9ec),
];
Color nameHue(String id) =>
    _nameHues[id.codeUnits.fold(0, (h, u) => (h * 31 + u) & 0xffff) %
        _nameHues.length];

/// Blends scrolling content into the scaffold without intercepting input.
///
/// The blend eases in and out rather than ramping linearly, so
/// the content has no visible edge where the fade starts or ends (Eli 12-05:
/// a linear fade "ramps slowly and then cuts off hard").
class ScrollEdgeFade extends StatelessWidget {
  const new({
    required this.extent,
    this.clearance = 0,
    this.bottom = false,
    this.overhang = 0,
    super.key,
  });
  final double extent;
  // A nonzero clearance puts the fade at the bottom with a solid band for
  // floating controls. The extent includes that band.
  final double clearance;

  /// A bottom fade without a solid band.
  final bool bottom;

  /// How far the fade reaches past the stack's bottom edge, under controls
  /// painted after the stack.
  final double overhang;

  static const _steps = 8;

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DoubleProperty("extent", extent))
      ..add(DoubleProperty("clearance", clearance))
      ..add(DiagnosticsProperty<bool>("bottom", bottom))
      ..add(DoubleProperty("overhang", overhang));
  }

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).scaffoldBackgroundColor;
    final bottom = this.bottom || clearance > 0 || overhang > 0;
    final solid = extent <= 0 ? 0.0 : clearance / extent;
    return Positioned(
      top: bottom ? null : 0,
      bottom: bottom ? -overhang : null,
      left: 0,
      right: 0,
      height: extent,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: bottom ? Alignment.bottomCenter : Alignment.topCenter,
              end: bottom ? Alignment.topCenter : Alignment.bottomCenter,
              colors: [
                for (var i = 0; i <= _steps; i++)
                  surface.withValues(
                    alpha: 1 - Curves.easeInOut.transform(i / _steps),
                  ),
              ],
              stops: [
                for (var i = 0; i <= _steps; i++)
                  solid + (1 - solid) * i / _steps,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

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
    fontFamilyFallback: const [emojiFamily],
    scaffoldBackgroundColor: scheme.surface,
    // M3 hover state layer: onSurface at 8% (filled buttons use their own
    // content colour through their styles). Ink clips to each element's
    // own shape; hover never splashes.
    hoverColor: scheme.onSurface.withValues(alpha: .08),
    listTileTheme: ListTileThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
    ),
    // Stock widgets take the locked mocks' shapes (stock1–3): menus in the
    // long-press menu's surface, pill fields like the composer, pill buttons.
    popupMenuTheme: PopupMenuThemeData(
      color: scheme.surfaceContainerHigh,
      surfaceTintColor: Colors.transparent,
      elevation: 3,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      menuPadding: const EdgeInsets.all(6),
      textStyle: type(14, FontWeight.w400, scheme.onSurface),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainer,
      contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
      hintStyle: type(15, FontWeight.w400, scheme.onSurfaceVariant),
      floatingLabelBehavior: FloatingLabelBehavior.never,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(24),
        borderSide: BorderSide(color: scheme.primary, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: const StadiumBorder(),
        textStyle: type(15, FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: const StadiumBorder(),
        textStyle: type(15, FontWeight.w600),
      ),
    ),
    // Selection as in smartcopy2: a primary wash and primary handles.
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: scheme.primary,
      selectionColor: scheme.primary.withValues(alpha: .35),
      selectionHandleColor: scheme.primary,
    ),
    switchTheme: const SwitchThemeData(
      thumbIcon: WidgetStatePropertyAll(null),
      trackOutlineWidth: WidgetStatePropertyAll(1.5),
    ),
  );
}

/// Settings (stock3, 9): an accent header over a grouped tonal card with
/// 24 dp corners; rows split by hairlines. No stock ListTile look.
class SettingsGroup extends StatelessWidget {
  const new(this.title, this.rows, {super.key});
  final String title;
  final List<Widget> rows;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Text(title, style: type(13, FontWeight.w600, s.primary)),
          ),
          // The card is the Material the rows' ink paints on, so hover and
          // press layers clip to its 24 dp corners, top and bottom rows
          // included.
          Material(
            color: s.surfaceContainerHigh,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, r) in rows.indexed) ...[
                  if (i > 0)
                    Divider(
                      height: 1,
                      indent: 16,
                      endIndent: 16,
                      color: s.outlineVariant.withValues(alpha: .5),
                    ),
                  r,
                ],
              ],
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
      ..add(StringProperty("title", title))
      ..add(IterableProperty<Widget>("rows", rows));
  }
}

/// One row in a [SettingsGroup]: title, optional detail line, and a trailing
/// switch or chevron. A switch row toggles from anywhere on the row.
class SettingsRow extends StatelessWidget {
  const new(
    this.title, {
    this.detail,
    this.leading,
    this.value,
    this.onChanged,
    this.onTap,
    super.key,
  });
  final String title;
  final String? detail;
  final Widget? leading;
  final bool? value;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final v = value;
    return InkWell(
      onTap: v != null && onChanged != null ? () => onChanged!(!v) : onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            spacing: 14,
            children: [
              ?leading,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: type(15, FontWeight.w400, s.onSurface)),
                    if (detail case final d?)
                      Text(
                        d,
                        style: type(12.5, FontWeight.w400, s.onSurfaceVariant),
                      ),
                  ],
                ),
              ),
              if (v != null)
                Switch(value: v, onChanged: onChanged)
              else if (onTap != null)
                Icon(
                  Symbols.chevron_right_rounded,
                  size: 20,
                  color: s.onSurfaceVariant,
                ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(StringProperty("title", title))
      ..add(StringProperty("detail", detail))
      ..add(FlagProperty("value", value: value, ifTrue: "on"))
      ..add(ObjectFlagProperty<ValueChanged<bool>?>.has("onChanged", onChanged))
      ..add(ObjectFlagProperty<VoidCallback?>.has("onTap", onTap));
  }
}

/// Empty state (stock3, 10): a 96 dp tonal circle with an icon, a title
/// saying what the screen is, and one line saying how to fill it.
class EmptyState extends StatelessWidget {
  const new(this.icon, this.title, this.line, {super.key});
  final IconData icon;
  final String title;
  final String line;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  color: s.surfaceContainerHigh,
                  shape: BoxShape.circle,
                ),
                child: Icon(icon, size: 40, color: s.onSurfaceVariant),
              ),
              const SizedBox(height: 24),
              Text(
                title,
                textAlign: TextAlign.center,
                style: type(22, FontWeight.w500, s.onSurface),
              ),
              const SizedBox(height: 10),
              Text(
                line,
                textAlign: TextAlign.center,
                style: type(
                  14,
                  FontWeight.w400,
                  s.onSurfaceVariant,
                ).copyWith(height: 21 / 14),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<IconData>("icon", icon))
      ..add(StringProperty("title", title))
      ..add(StringProperty("line", line));
  }
}

/// Loading (stock1, 1): the Loom knot instead of a spinner, breathing; a bar
/// and a label only when there is a real count to show.
class KnotLoader extends HookWidget {
  const new({this.done, this.total, this.label, super.key});
  final int? done;
  final int? total;
  final String? label;

  @override
  Widget build(BuildContext c) {
    final s = Theme.of(c).colorScheme;
    final still = MediaQuery.disableAnimationsOf(c);
    final pulse = useAnimationController(
      duration: const Duration(milliseconds: 1400),
    );
    useEffect(() {
      if (!still) pulse.repeat(reverse: true);
      return null;
    }, [still]);
    final counted = done != null && total != null && total! > 0;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FadeTransition(
            opacity: Tween<double>(begin: .55, end: 1).animate(pulse),
            child: SvgPicture.asset(
              "assets/loom-logo.svg",
              width: 72,
              height: 72,
              semanticsLabel: "Loading",
            ),
          ),
          if (counted) ...[
            const SizedBox(height: 28),
            SizedBox(
              width: 140,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: done! / total!,
                  minHeight: 4,
                  color: s.primary,
                  backgroundColor: s.surfaceContainerHigh,
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              label ?? "Syncing $done of $total chats",
              style: type(13, FontWeight.w400, s.onSurfaceVariant),
            ),
          ],
        ],
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(IntProperty("done", done))
      ..add(IntProperty("total", total))
      ..add(StringProperty("label", label));
  }
}

TextStyle type(
  double size, [
  FontWeight weight = FontWeight.w400,
  Color? color,
]) => TextStyle(fontSize: size, fontWeight: weight, color: color, height: 1.24);
/// A message bubble's text: 16 px on 21 px lines, and its padding, which
/// with one line make Beeper's 41 dp bubble (Parker 12-08).
TextStyle bubbleText(Color color) =>
    type(16, FontWeight.w400, color).copyWith(height: 21 / 16);
const bubblePadding = EdgeInsets.symmetric(horizontal: 14, vertical: 10);

String clock(DateTime t) =>
    '${t.hour % 12 == 0 ? 12 : t.hour % 12}:${t.minute.toString().padLeft(2, '0')}';

class Section extends StatelessWidget {
  const new(this.label, {this.detail, super.key});
  final String label;
  final String? detail;
  @override
  Widget build(BuildContext c) => Padding(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 10),
    child: Row(
      children: [
        Text(label, style: type(13, FontWeight.w600, c.muted)),
        const SizedBox(width: 12),
        const Spacer(),
        if (detail != null) ...[
          const SizedBox(width: 12),
          Text(
            detail!,
            style: type(12, FontWeight.w400, c.muted).merge(figures),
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
  _ => const Color(0xffc4c6cf),
};

/// A network badge: the real app icon in Beeper's rounded-square style
/// (locked 12-02 18:52 to 18:57; icons from the design lab set, NAS
/// loom/icons). Only unrecognized protocols use the generic bridge mark.
class Mark extends StatelessWidget {
  const new(this.net, {this.size = 20, this.element = false, super.key});
  final Network net;
  final double size;
  final bool element;
  @override
  Widget build(BuildContext c) {
    final badge = c.dark ? net.darkBadge ?? net.badge : net.badge;
    return Semantics(
      label: element ? "Element" : net.label,
      image: true,
      child: element
          ? SvgPicture.asset("assets/element.svg", width: size, height: size)
          : badge.endsWith(".png")
          ? Image.asset("assets/badges/$badge", width: size, height: size)
          : SvgPicture.asset("assets/badges/$badge", width: size, height: size),
    );
  }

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
    this.photoSource,
    super.key,
  });
  final Contact p;
  final double size;
  final bool badges;
  final String? active;

  /// A media source to show when the room itself has no avatar, such as a
  /// DM partner's avatar taken from their messages.
  final String? photoSource;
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
    // One badge per network (merged contacts often have several rooms on
    // the same network), the active one in front. Past three, show two
    // marks and a +N pill so the fan stays inside the avatar.
    final nets = <Network>[];
    for (final r in routes.reversed) {
      if (!nets.contains(r.network)) nets.add(r.network);
    }
    final extra = nets.length > 3 ? nets.length - 2 : 0;
    final shown = (extra > 0 ? nets.take(2) : nets).toList().reversed.toList();
    final slots = shown.length + (extra > 0 ? 1 : 0);
    // Mock geometry: a 16 dp badge on 40 dp avatars, 20 dp on 64 dp pins,
    // cut out of the avatar by a 2 dp surface ring. The ring sits inside
    // the avatar's square bounds so nothing pokes past its lower-right
    // edge (review 12-03); more networks fan out to the left.
    // Small avatars take a 14 dp mark and a 1.5 dp ring, inside the
    // avatar's bounds, so the ring's rounded corner clears a centred
    // initial (review 12-03); desktop9's 16 dp mark only fits by
    // overhanging the circle, which round 3 ruled out.
    // A live room's own avatar, or its DM partner's.
    final session = ref.watch(accountProvider).value;
    final rooms = session == null || photo != null
        ? null
        : ref.watch(roomListProvider(session)).value;
    final ids = {for (final r in p.routes) r.roomId};
    final source =
        rooms
            ?.where((r) => ids.contains(r.id) && r.avatar != null)
            .firstOrNull
            ?.avatar ??
        photoSource;
    // A group without a photo shows two of its people, the most recently
    // active in front (Eli 12-05; Beeper's stacked faces).
    final faces = source != null || photo != null
        ? const <Typer>[]
        : rooms
                  ?.where((r) => ids.contains(r.id) && r.faces.length >= 2)
                  .firstOrNull
                  ?.faces ??
              const <Typer>[];
    final mark = size >= 56 ? 20.0 : 14.0;
    final ring = size >= 56 ? 2.0 : 1.5;
    final step = mark * .75;
    final bg = Theme.of(c).scaffoldBackgroundColor;
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          if (faces.length >= 2 && session != null)
            _FaceStack(session: session, faces: faces, size: size)
          else
            ClipOval(
              child: Container(
                width: size,
                height: size,
                // A visible tonal circle on both the sidebar and the pane
                // (review 12-03), so the badge sits on something.
                color: Theme.of(c).colorScheme.surfaceContainerHighest,
                alignment: Alignment.center,
                child: photo == null && source != null && session != null
                    ? MatrixPhoto(
                        session: session,
                        source: source,
                        size: size,
                        fallback: _initial(p, size),
                      )
                    : photo != null
                    ? Image.asset(
                        "assets/avatars/$photo.jpg",
                        width: size,
                        height: size,
                        fit: BoxFit.cover,
                      )
                    : _initial(p, size),
              ),
            ),
          if (badges && nets.isNotEmpty)
            Positioned(
              bottom: 0,
              right: 0,
              child: SizedBox(
                width: mark + 2 * ring + (slots - 1) * step,
                height: mark + 2 * ring,
                child: Stack(
                  children: [
                    for (final (i, n) in shown.indexed)
                      Positioned(
                        right: (shown.length - 1 - i) * step,
                        top: 0,
                        child: Container(
                          padding: EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(
                              mark * .35 + ring,
                            ),
                          ),
                          child: Mark(n, size: mark, element: p.id == "theo"),
                        ),
                      ),
                    // The +N pill draws last, on top of the fan, so a mark
                    // never covers its count (review 12-03).
                    if (extra > 0)
                      Positioned(
                        left: 0,
                        top: 0,
                        child: Container(
                          padding: EdgeInsets.all(ring),
                          decoration: BoxDecoration(
                            color: bg,
                            borderRadius: BorderRadius.circular(
                              mark * .35 + ring,
                            ),
                          ),
                          child: Container(
                            width: mark,
                            height: mark,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: Theme.of(c)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(mark * .35),
                            ),
                            child: Text(
                              "+$extra",
                              style: type(
                                mark * .55,
                                FontWeight.w700,
                                Theme.of(c).colorScheme.onSurface,
                              ).copyWith(height: 1),
                            ),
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
      ..add(StringProperty("photoSource", photoSource))
      ..add(StringProperty("active", active));
  }
}

class Brand extends StatelessWidget {
  const new({super.key});
  @override
  Widget build(BuildContext c) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Knot(size: 28),
      const SizedBox(width: 10),
      Text("Loom", style: type(22, FontWeight.w600)),
    ],
  );
}

/// Two people as one avatar: the older face up and to the right, the most
/// recent one down and to the left in front, cut out of it by a ring. The
/// diagonal runs this way so the network badge in the lower right corner
/// never covers a face's initial.
class _FaceStack extends StatelessWidget {
  const new({required this.session, required this.faces, required this.size});
  final LoomSession session;
  final List<Typer> faces;
  final double size;

  @override
  Widget build(BuildContext c) {
    final face = size * .64;
    final ring = size >= 56 ? 2.0 : 1.5;
    final s = Theme.of(c).colorScheme;
    Widget one(Typer t) => ClipOval(
      child: Container(
        width: face,
        height: face,
        color: s.surfaceContainerHighest,
        alignment: Alignment.center,
        child: MatrixPhoto(
          session: session,
          source: t.avatar,
          size: face,
          fallback: Text(
            t.name.trim().isEmpty
                ? "?"
                : t.name.trim().characters.first.toUpperCase(),
            style: type(face * .42, FontWeight.w500).copyWith(height: 1),
          ),
        ),
      ),
    );
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        children: [
          Positioned(right: 0, top: 0, child: one(faces[1])),
          Positioned(
            left: 0,
            bottom: 0,
            child: Container(
              padding: EdgeInsets.all(ring),
              decoration: BoxDecoration(
                color: Theme.of(c).scaffoldBackgroundColor,
                shape: BoxShape.circle,
              ),
              child: one(faces[0]),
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
      ..add(IterableProperty<Typer>("faces", faces))
      ..add(DoubleProperty("size", size));
  }
}

/// The avatar's initial (or an icon) when there is no photo.
///
/// Number-only contacts get a person, not "+" (review
/// 12-03); small avatars take one letter so it stays
/// clear of the badge.
Widget _initial(Contact p, double size) =>
    p.kind == Kind.chats && !RegExp(r"^[+\d\s().-]*$").hasMatch(p.name)
    ? Text(
        p.name
            .trim()
            .split(RegExp(r"\s+"))
            .where((s) => s.isNotEmpty)
            .take(size >= 56 ? 2 : 1)
            .map((s) => s.characters.first.toUpperCase())
            .join(),
        textAlign: TextAlign.center,
        style: type(size * (size >= 56 ? .4 : .36), FontWeight.w500).copyWith(
          height: 1,
          leadingDistribution: TextLeadingDistribution.even,
        ),
      )
    : Icon(
        p.kind == Kind.chats
            ? Symbols.person_rounded
            : p.kind == Kind.channels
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
        size: size * (size >= 56 ? .48 : .44),
      );
