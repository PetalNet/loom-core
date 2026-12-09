import "package:http/http.dart" as http;
import "package:riverpod_annotation/riverpod_annotation.dart";

part "http.g.dart";

/// The app's one HTTP client, closed with the provider container. Tests
/// override it with a `MockClient`.
@Riverpod(keepAlive: true)
http.Client httpClient(Ref ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
}
