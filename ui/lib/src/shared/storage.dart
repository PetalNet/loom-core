import "dart:async";
import "dart:convert";

import "package:hooks_riverpod/experimental/persist.dart";
import "package:riverpod_annotation/riverpod_annotation.dart";
import "package:shared_preferences/shared_preferences.dart";

part "storage.g.dart";

@Riverpod(keepAlive: true)
SharedPreferences? deviceSettings(Ref ref) => null;

/// Offline cache for Riverpod's `persist`. SharedPreferences is synchronous
/// after start-up, so cached rooms and timelines paint in the first frame;
/// on the web it is the page's localStorage.
final class PrefsStorage extends Storage<String, String> {
  new(this.prefs);
  final SharedPreferences prefs;
  static const _prefix = "cache.";

  @override
  void deleteOutOfDate() {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final key in prefs.getKeys().where((k) => k.startsWith(_prefix))) {
      final expires = (jsonDecode(
        prefs.getString(key) ?? "{}",
      ) as Map<String, Object?>)["x"];
      if (expires is int && expires < now) unawaited(prefs.remove(key));
    }
  }

  @override
  PersistedData<String>? read(String key) {
    final raw = prefs.getString("$_prefix$key");
    if (raw == null) return null;
    final m = jsonDecode(raw) as Map<String, Object?>;
    final expires = m["x"] as int?;
    return PersistedData(
      m["d"]! as String,
      destroyKey: m["k"] as String?,
      expireAt: expires == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(expires),
    );
  }

  @override
  Future<void> write(String key, String value, StorageOptions options) =>
      prefs.setString(
        "$_prefix$key",
        jsonEncode({
          "d": value,
          "k": options.destroyKey,
          "x": switch (options.cacheTime.duration) {
            final d? => DateTime.now().add(d).millisecondsSinceEpoch,
            null => null,
          },
        }),
      );

  @override
  Future<void> delete(String key) => prefs.remove("$_prefix$key");
}

/// Null when no device settings are injected (tests): nothing is persisted.
@Riverpod(keepAlive: true)
Storage<String, String>? cacheStorage(Ref ref) =>
    switch (ref.watch(deviceSettingsProvider)) {
      final prefs? => PrefsStorage(prefs),
      null => null,
    };
