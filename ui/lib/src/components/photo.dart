import "dart:async";
import "package:flutter/foundation.dart";
import "package:flutter_hooks/flutter_hooks.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:material_symbols_icons/symbols.dart";
import "package:material_ui/material_ui.dart";

import "../../providers.dart";
import "../app/theme.dart";
import "../features/session/domain/session.dart";
import "../shared/debug.dart";

/// A Matrix avatar in a circle: [fallback] (the initial) until the 96 px
/// crop thumbnail arrives, then a short cross-fade to the photo.
class MatrixPhoto extends HookConsumerWidget {
  const new({
    required this.session,
    required this.source,
    required this.size,
    required this.fallback,
    super.key,
  });
  final LoomSession session;
  final String? source;
  final double size;
  final Widget fallback;

  @override
  Widget build(BuildContext c, WidgetRef ref) {
    final src = source;
    final px = size <= 48 ? 96 : (size * 2).round();
    Uint8List? bytes;
    if (src != null) {
      final photo = mediaBytesProvider(session, src, width: px, height: px);
      ref.listen(photo, (_, next) {
        if (next.hasError) trace("avatar: ${next.error}");
      });
      bytes = ref.watch(photo).value;
      if (bytes?.isEmpty ?? false) bytes = null;
    }
    final key = "$src@$px";
    // Already loaded when this source first showed here: no fade, so
    // scrolling back never flickers.
    // ignore_keys: bytes, key
    final cached = useMemoized(() => bytes != null, [key]);
    final photo = bytes == null
        ? null
        : Image.memory(
            bytes,
            key: ValueKey(key),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
          );
    if (cached) return photo!;
    return AnimatedSwitcher(
      duration: c.motion == Duration.zero
          ? Duration.zero
          : const Duration(milliseconds: 200),
      child: photo ?? KeyedSubtree(key: const ValueKey(0), child: fallback),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(StringProperty("source", source))
      ..add(DoubleProperty("size", size));
  }
}

/// This account's photo, or the person placeholder until it loads (or when
/// there is none).
class AccountPhoto extends HookWidget {
  const new({required this.session, required this.size, super.key});
  final LoomSession session;
  final double size;

  static final _sources = Expando<Future<String?>>();

  @override
  Widget build(BuildContext c) {
    final source = useFuture(
      _sources[session] ??= session.ownAvatar().catchError((Object _) => null),
    ).data;
    final placeholder = CircleAvatar(
      radius: size / 2,
      backgroundColor: Theme.of(c).colorScheme.primaryContainer,
      child: Icon(Symbols.person_rounded, size: size * .56),
    );
    return SizedBox.square(
      dimension: size,
      child: ClipOval(
        child: MatrixPhoto(
          session: session,
          source: source,
          size: size,
          fallback: placeholder,
        ),
      ),
    );
  }

  @override
  void debugFillProperties(DiagnosticPropertiesBuilder properties) {
    super.debugFillProperties(properties);
    properties
      ..add(DiagnosticsProperty<LoomSession>("session", session))
      ..add(DoubleProperty("size", size));
  }
}
