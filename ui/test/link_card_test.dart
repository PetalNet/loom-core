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
    // The domain a Markdown label shows, for lookalike checks.
    expect(firstLink("[paypal.com](https://bit.ly/x)")!.shown, "paypal.com");
    expect(
      firstLink("[https://www.paypal.com/x](https://bit.ly/x)")!.shown,
      "www.paypal.com",
    );
    expect(firstLink("[read this](https://bit.ly/x)")!.shown, isNull);
    expect(firstLink("https://bit.ly/x")!.shown, isNull);
  });

  test("tracked links: only trackers go, other parameters stay as written", () {
    String clean(String text, {Set<String> keep = const {}}) {
      var out = text;
      for (final f in trackedLinks(text, keep: keep).reversed) {
        out = out.replaceRange(f.start, f.end, f.clean);
      }
      return out;
    }

    expect(
      clean("see https://a.com/x?utm_source=s&id=7&fbclid=Iw%20A#top now"),
      "see https://a.com/x?id=7#top now",
    );
    expect(
      trackedLinks("https://youtu.be/v?si=abc&t=30").single.removed,
      ["si"],
    );
    // Only trackers: the query goes with them.
    expect(clean("https://a.com/?UTM_Medium=x"), "https://a.com/");
    // A Markdown link's target is cleaned, its label is not.
    expect(
      clean("[a.com?si=1](https://a.com/p?si=1)"),
      "[a.com?si=1](https://a.com/p)",
    );
    // Similar names (sid, a bare utm) are not trackers.
    expect(trackedLinks("https://a.com/?sid=1&utm=2"), isEmpty);
    // Links the user chose to keep.
    expect(
      clean("https://a.com/?si=1", keep: {"https://a.com/?si=1"}),
      "https://a.com/?si=1",
    );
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
  testWidgets("a link with trackers gets a shield that opens the details", (
    t,
  ) async {
    await show(t, "$article?utm_source=x&fbclid=y", whole: true);
    expect(find.text("REMOVED"), findsNothing);
    await t.tap(find.byTooltip("Link details"));
    await t.pump();
    expect(find.text("REMOVED"), findsOneWidget);
    expect(find.text("utm_source, fbclid"), findsOneWidget);
    expect(find.text("SENT"), findsNothing);
    expect(find.text("Open clean link"), findsOneWidget);
    await t.tap(find.byTooltip("Hide link details"));
    await t.pump();
    expect(find.text("REMOVED"), findsNothing);
  });
  testWidgets("a clean link has no shield", (t) async {
    await show(t, article, whole: true);
    expect(find.byTooltip("Link details"), findsNothing);
  });
  testWidgets("a link that lands on another site shows where it goes", (
    t,
  ) async {
    await t.runAsync(() async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkCard(
              session: _Redirecting(),
              uri: Uri.parse("https://share.google/x7Kq2"),
              whole: true,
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
    await t.tap(find.byTooltip("Link details"));
    await t.pump();
    expect(find.text("https://share.google/x7Kq2"), findsOneWidget);
    expect(find.text("REALLY GOES TO"), findsOneWidget);
    expect(find.text("REMOVED"), findsNothing);
    expect(find.text("Open link"), findsOneWidget);
  });
  testWidgets("a lookalike site gets a warning instead of a preview", (
    t,
  ) async {
    await t.runAsync(() async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkCard(
              session: _Lookalike(),
              uri: Uri.parse("https://bit.ly/3xAa"),
              whole: true,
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
    expect(
      find.text(
        "Lookalike site. The bit.ly link lands on androidauth0rity-login.com, "
        "which imitates androidauthority.com. No preview was loaded.",
      ),
      findsOneWidget,
    );
    expect(find.byType(Image), findsNothing);
    // Tapping the card shows the details rather than opening the site.
    await t.tap(find.textContaining("Lookalike site."));
    await t.pump();
    expect(find.text("REALLY GOES TO"), findsOneWidget);
    expect(find.text("Open anyway"), findsOneWidget);
    await t.tap(find.text("Don't open"));
    await t.pump();
    expect(find.text("REALLY GOES TO"), findsNothing);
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
            "removed": ["utm_source"],
            "title": "Story",
            "site_name": "News",
            "image": "/_preview/image/abc",
          }),
          base,
          "https://t.example/x?utm_source=a",
        ))!;
        expect(p.url, Uri.parse("https://news.example/story"));
        expect(p.title, "Story");
        expect(p.removed, ["utm_source"]);
        expect(p.image, [1, 2, 3]);
        expect(
          asked.first.queryParameters["url"],
          "https://t.example/x?utm_source=a",
        );
        expect(asked.map((u) => u.host), everyElement("app.example"));
        expect(asked.last.path, "/_preview/image/abc");
      },
    );

    test(
      "a lookalike comes back with no preview, and the shown domain is sent",
      () async {
        final p = (await fetchLinkPreview(
          service(200, {
            "final_url": "https://androidauth0rity-login.com/",
            "lookalike": "androidauthority.com",
          }),
          base,
          "https://bit.ly/x",
          shown: "androidauthority.com",
        ))!;
        expect(p.lookalike, "androidauthority.com");
        expect(p.title, isNull);
        expect(asked.single.queryParameters["shown"], "androidauthority.com");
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

/// A short link the service followed to another site.
class _Redirecting extends MockLoom {
  @override
  Future<LinkPreview?> linkPreview({
    required String url,
    String? shown,
  }) async => (
    url: Uri.parse("https://www.androidauthority.com/story-3742511/"),
    removed: const <String>[],
    lookalike: null,
    title: "Story",
    siteName: null,
    image: null,
  );
}

/// A short link the service found landing on a lookalike of another site.
class _Lookalike extends MockLoom {
  @override
  Future<LinkPreview?> linkPreview({
    required String url,
    String? shown,
  }) async => (
    url: Uri.parse("https://androidauth0rity-login.com/verify"),
    removed: const <String>[],
    lookalike: "androidauthority.com",
    title: null,
    siteName: null,
    image: null,
  );
}
