import "dart:js_interop";

import "storage.dart";

@JS("loomCache")
external JSPromise<_LoomCache?>? get _loomCache;

extension type _LoomCache._(JSObject _) implements JSObject {
  external JSObject get entries;
  external JSPromise<JSString> seal(String name, String plain);
}

/// The key and decrypted caches index.html started loading before Dart, or
/// null when the browser couldn't make a key.
Future<CacheSeal?> openCacheSeal() async {
  try {
    final cache = await _loomCache?.toDart;
    if (cache == null) return null;
    return CacheSeal(
      {
        for (final MapEntry(:key, :value)
            in (cache.entries.dartify()! as Map<Object?, Object?>).entries)
          key! as String: value! as String,
      },
      (name, plain) async => (await cache.seal(name, plain).toDart).toDart,
    );
  } on Object {
    return null;
  }
}
