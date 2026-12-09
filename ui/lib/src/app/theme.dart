import "dart:async";
import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

import "../features/session/domain/session.dart";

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

TextStyle type(
  double size, [
  FontWeight weight = FontWeight.w400,
  Color? color,
]) => TextStyle(fontSize: size, fontWeight: weight, color: color, height: 1.24);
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
