import "storage.dart";

/// Native caches live in the app's private storage and need no seal.
Future<CacheSeal?> openCacheSeal() async => null;
