import "dart:async";
import "dart:collection";

import "package:flutter/foundation.dart" show Uint8List;
import "package:flutter_hooks/flutter_hooks.dart";

import "debug.dart";
import "style.dart";

/// At most this many avatar downloads at once; the rest wait their turn,
/// and a row scrolled away before its turn never asks at all.
const _poolSize = 8;
var _running = 0;
final _waiting = Queue<(Completer<void>, bool Function())>();

Future<T?> _pooled<T>(bool Function() wanted, Future<T> Function() run) async {
  if (_running >= _poolSize) {
    final turn = Completer<void>();
    _waiting.add((turn, wanted));
    await turn.future;
  }
  if (!wanted()) {
    _next();
    return null;
  }
  _running++;
  try {
    return await run();
  } finally {
    _running--;
    _next();
  }
}

void _next() {
  while (_waiting.isNotEmpty && _running < _poolSize) {
    final (turn, wanted) = _waiting.removeFirst();
    if (wanted()) {
      turn.complete();
      return;
    }
    turn.complete();
  }
}

/// Decoded once per process; the SDK's media store (IndexedDB on web, the
/// SQLite store elsewhere) keeps them across reloads.
final _photos = <String, Uint8List>{};

/// A Matrix avatar in a circle: [fallback] (the initial) until the 96 px
/// crop thumbnail arrives, then a short cross-fade to the photo.
class MatrixPhoto extends HookWidget {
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
  Widget build(BuildContext c) {
    final src = source;
    final px = size <= 48 ? 96 : (size * 2).round();
    final key = "$src@$px";
    final cached = src == null ? null : _photos[key];
    // The photo downloaded here, with the source it is of.
    final got = useState<(String, Uint8List)?>(null);
    useEffect(() {
      if (src == null || cached != null) return null;
      var alive = true;
      unawaited(
        _pooled(
              () => alive,
              () => session.mediaBytes(source: src, width: px, height: px),
            )
            .then((bytes) {
              if (bytes == null || bytes.isEmpty) return;
              final b = Uint8List.fromList(bytes);
              _photos[key] = b;
              if (alive) got.value = (key, b);
            })
            .catchError((Object e) => trace("avatar: $e")),
      );
      return () => alive = false;
    }, [key]);
    // The element can outlive its source, so [got] may hold another
    // source's photo, or nothing when that one failed while this one is
    // already cached.
    final bytes = cached ?? (got.value?.$1 == key ? got.value?.$2 : null);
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
    // Already cached: no fade, so scrolling back never flickers.
    if (cached != null) return photo!;
    return AnimatedSwitcher(
      duration: motion(c) == Duration.zero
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
