import "dart:convert";

import "package:flutter_test/flutter_test.dart";
import "package:http/http.dart" as http;
import "package:http/testing.dart";
import "package:loom_ui_shell/body_text.dart";
import "package:loom_ui_shell/link_card.dart";
import "package:loom_ui_shell/link_preview.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  test("the first web link, and whether it is the whole message", () {
    final only = firstLink("  https://www.androidauthority.com/a-b-123/ ")!;
    expect(only.uri.host, "www.androidauthority.com");
    expect(only.whole, isTrue);
    final inText = firstLink("see (https://x.org/a), then [b](https://y.org)")!;
    expect(inText.uri.toString(), "https://x.org/a");
    expect(inText.whole, isFalse);
    // A Markdown link shows its label, so the text around it stays.
    expect(firstLink("[read](https://y.org)")!.whole, isFalse);
    expect(firstLink("no links here, ftp://x.org"), isNull);
  });

  // The preview loads an asset and decodes it, which needs real async.
  Future<void> show(WidgetTester t, String url, {required bool whole}) =>
      t.runAsync(() async {
        await t.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LinkCard(
                session: MockLoom(),
                uri: Uri.parse(url),
                whole: whole,
                own: false,
                bubble: const Text("bubble"),
              ),
            ),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await t.pump();
        }
      });

  const article =
      "https://www.androidauthority.com/google-messages-web-3742511/";
  testWidgets("a previewed link adds its card under the text", (t) async {
    await show(t, article, whole: false);
    expect(find.text("bubble"), findsOneWidget);
    expect(find.textContaining("Google Messages for web"), findsOneWidget);
  });
  testWidgets("a message that is only the link becomes the card", (t) async {
    await show(t, article, whole: true);
    expect(find.text("bubble"), findsNothing);
    expect(find.textContaining("Google Messages for web"), findsOneWidget);
  });
  testWidgets("without a preview the bubble's own link stays", (t) async {
    await show(t, "https://example.org/nothing", whole: true);
    expect(find.text("bubble"), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  group("the preview service", () {
    final base = Uri.parse("https://app.example/_preview/");
    final asked = <Uri>[];
    MockClient service(int status, Map<String, Object?> body) =>
        MockClient((r) async {
          asked.add(r.url);
          if (r.url.path.startsWith("/_preview/image/")) {
            return http.Response.bytes([1, 2, 3], 200);
          }
          return http.Response(jsonEncode(body), status);
        });
    setUp(asked.clear);

    test(
      "a preview opens its final link and its image comes from the service",
      () async {
        final p = (await fetchLinkPreview(
          service(200, {
            "final_url": "https://news.example/story",
            "title": "Story",
            "site_name": "News",
            "image": "/_preview/image/abc",
          }),
          base,
          "https://t.example/x?utm_source=a",
        ))!;
        expect(p.url, Uri.parse("https://news.example/story"));
        expect(p.title, "Story");
        expect(p.image, [1, 2, 3]);
        expect(
          asked.first.queryParameters["url"],
          "https://t.example/x?utm_source=a",
        );
        expect(asked.map((u) => u.host), everyElement("app.example"));
        expect(asked.last.path, "/_preview/image/abc");
      },
    );

    test("no preview and a refused link show no card", () async {
      for (final status in [404, 422]) {
        expect(
          await fetchLinkPreview(service(status, {}), base, "https://a.b"),
          isNull,
        );
      }
      expect(
        await fetchLinkPreview(
          service(200, {"final_url": "https://a.b"}),
          base,
          "https://a.b",
        ),
        isNull,
      );
    });

    test(
      "an unreachable service is an error, so a later view asks again",
      () async {
        await expectLater(
          fetchLinkPreview(service(502, {}), base, "https://a.b"),
          throwsA(isA<http.ClientException>()),
        );
      },
    );
  });
}
