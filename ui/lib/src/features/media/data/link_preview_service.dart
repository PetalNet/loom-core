// Link previews from the loom-preview service (loom-core preview/, #172):
// the service fetches the page and its image, never the device. The web
// build finds it at its own origin under /_preview/, behind the same gate
// as the app; other builds need --dart-define=LOOM_PREVIEW_URL=<base>/.
import "dart:convert";

import "package:flutter/foundation.dart";
import "package:http/http.dart" as http;

import "../../../../loom.dart";

const _configured = String.fromEnvironment("LOOM_PREVIEW_URL");

/// Where the preview service is, or null when this build has none.
final Uri? previewService = _configured.isNotEmpty
    ? Uri.parse(_configured.endsWith("/") ? _configured : "$_configured/")
    : kIsWeb
    ? Uri.base.resolve("/_preview/")
    : null;

/// The service at [base]'s preview of [url]: null when it has none or
/// refuses the link; throws when it cannot be reached, so a later view asks
/// again.
Future<LinkPreview?> fetchLinkPreview(
  http.Client client,
  Uri base,
  String url, {
  String? shown,
}) async {
  final response = await client.get(
    base
        .resolve("preview")
        .replace(queryParameters: {"url": url, "shown": ?shown}),
  );
  if (response.statusCode case 404 || 422) return null;
  if (response.statusCode != 200) {
    throw http.ClientException("preview ${response.statusCode}");
  }
  final json = jsonDecode(response.body) as Map<String, Object?>;
  final title = json["title"] as String?;
  final lookalike = json["lookalike"] as String?;
  Future<Uint8List?> load(String? path) async {
    if (path == null) return null;
    final got = await client.get(base.resolve(path));
    return got.statusCode == 200 ? got.bodyBytes : null;
  }

  final (bytes, icon) = await (
    load(json["image"] as String?),
    load(json["icon"] as String?),
  ).wait;
  if (title == null && bytes == null && lookalike == null) return null;
  return (
    url: Uri.parse(json["final_url"] as String? ?? url),
    removed: [...?(json["removed"] as List<Object?>?)?.whereType<String>()],
    lookalike: lookalike,
    title: title,
    siteName: json["site_name"] as String?,
    image: bytes,
    icon: icon,
  );
}
