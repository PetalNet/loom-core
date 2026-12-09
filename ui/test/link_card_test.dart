import "dart:convert";

import "package:checks/checks.dart";
import "package:flutter_checks/flutter_checks.dart";
import "package:flutter_test/flutter_test.dart";
import "package:hooks_riverpod/hooks_riverpod.dart";
import "package:http/http.dart" as http;
import "package:http/testing.dart";
import "package:loom_ui_shell/body_text.dart";
import "package:loom_ui_shell/link_card.dart";
import "package:loom_ui_shell/link_preview.dart";
import "package:loom_ui_shell/mock.dart";
import "package:loom_ui_shell/providers.dart";
import "package:loom_ui_shell/style.dart";

void main() {
  test("the first web link, and whether it is the whole message", () {
    final only = firstLink("  https://www.androidauthority.com/a-b-123/ ")!;
    check(only.uri.host).equals("www.androidauthority.com");
    check(only.whole).isTrue();
    final inText = firstLink("see (https://x.org/a), then [b](https://y.org)")!;
    check(inText.uri.toString()).equals("https://x.org/a");
    check(inText.whole).isFalse();
    // A Markdown link shows its label, so the text around it stays.
    check(firstLink("[read](https://y.org)")!.whole).isFalse();
    check(firstLink("no links here, ftp://x.org")).isNull();
    // The domain a Markdown label shows, for lookalike checks.
    check(firstLink("[paypal.com](https://bit.ly/x)")!.shown)
        .equals("paypal.com");
    check(firstLink("[https://www.paypal.com/x](https://bit.ly/x)")!.shown)
        .equals("www.paypal.com");
    check(firstLink("[read this](https://bit.ly/x)")!.shown).isNull();
    check(firstLink("https://bit.ly/x")!.shown).isNull();
  });

  test("tracked links: only trackers go, other parameters stay as written", () {
    String clean(String text, {Set<String> keep = const {}}) {
      var out = text;
      for (final f in trackedLinks(text, keep: keep).reversed) {
        out = out.replaceRange(f.start, f.end, f.clean);
      }
      return out;
    }

    check(clean("see https://a.com/x?utm_source=s&id=7&fbclid=Iw%20A#top now"))
        .equals("see https://a.com/x?id=7#top now");
    check(trackedLinks("https://youtu.be/v?si=abc&t=30").single.removed)
        .deepEquals(["si"]);
    // Only trackers: the query goes with them.
    check(clean("https://a.com/?UTM_Medium=x")).equals("https://a.com/");
    // A Markdown link's target is cleaned, its label is not.
    check(clean("[a.com?si=1](https://a.com/p?si=1)"))
        .equals("[a.com?si=1](https://a.com/p)");
    // Similar names (sid, a bare utm) are not trackers.
    check(trackedLinks("https://a.com/?sid=1&utm=2")).isEmpty();
    // Links the user chose to keep.
    check(clean("https://a.com/?si=1", keep: {"https://a.com/?si=1"}))
        .equals("https://a.com/?si=1");
  });

  // The preview loads an asset and decodes it, which needs real async.
  Future<void> show(WidgetTester t, String url, {required bool whole}) =>
      t.runAsync(() async {
        await t.pumpWidget(
          ProviderScope(
            child: MaterialApp(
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
    check(find.text("bubble")).findsOne();
    check(find.textContaining("Google Messages for web")).findsOne();
  });
  testWidgets("a message that is only the link becomes the card", (t) async {
    await show(t, article, whole: true);
    check(find.text("bubble")).findsNothing();
    check(find.textContaining("Google Messages for web")).findsOne();
  });
  testWidgets("a link with trackers gets a shield that opens the details", (
    t,
  ) async {
    await show(t, "$article?utm_source=x&fbclid=y", whole: true);
    check(find.text("REMOVED")).findsNothing();
    await t.tap(find.byTooltip("Link details"));
    await t.pump();
    check(find.text("REMOVED")).findsOne();
    check(find.text("utm_source, fbclid")).findsOne();
    check(find.text("SENT")).findsNothing();
    check(find.text("Open clean link")).findsOne();
    await t.tap(find.byTooltip("Hide link details"));
    await t.pump();
    check(find.text("REMOVED")).findsNothing();
  });
  testWidgets("a clean link has no shield", (t) async {
    await show(t, article, whole: true);
    check(find.byTooltip("Link details")).findsNothing();
  });
  testWidgets("a link that lands on another site shows where it goes", (
    t,
  ) async {
    await t.runAsync(() async {
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(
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
        ),
      );
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await t.pump();
      }
    });
    await t.tap(find.byTooltip("Link details"));
    await t.pump();
    check(find.text("https://share.google/x7Kq2")).findsOne();
    check(find.text("REALLY GOES TO")).findsOne();
    check(find.text("REMOVED")).findsNothing();
    check(find.text("Open link")).findsOne();
  });
  testWidgets("a lookalike site gets a warning instead of a preview", (
    t,
  ) async {
    await t.runAsync(() async {
      await t.pumpWidget(
        ProviderScope(
          child: MaterialApp(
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
        ),
      );
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await t.pump();
      }
    });
    check(
      find.text(
        "Lookalike site. The bit.ly link lands on androidauth0rity-login.com, "
        "which imitates androidauthority.com. No preview was loaded.",
      ),
    ).findsOne();
    check(find.byType(Image)).findsNothing();
    // Tapping the card shows the details rather than opening the site.
    await t.tap(find.textContaining("Lookalike site."));
    await t.pump();
    check(find.text("REALLY GOES TO")).findsOne();
    check(find.text("Open anyway")).findsOne();
    await t.tap(find.text("Don't open"));
    await t.pump();
    check(find.text("REALLY GOES TO")).findsNothing();
  });
  testWidgets("without a preview the bubble's own link stays", (t) async {
    await show(t, "https://example.org/nothing", whole: true);
    check(find.text("bubble")).findsOne();
    check(find.byType(Image)).findsNothing();
  });

  // #287 addendum: the HTTP client is injected, so a test can stand in
  // for the preview service.
  testWidgets("link previews go through the injected HTTP client", (t) async {
    final asked = <Uri>[];
    final service = MockClient((r) async {
      asked.add(r.url);
      return http.Response(
        jsonEncode({
          "final_url": "https://news.example/story",
          "title": "Injected story",
        }),
        200,
      );
    });
    await t.runAsync(() async {
      await t.pumpWidget(
        ProviderScope(
          overrides: [httpClientProvider.overrideWithValue(service)],
          child: MaterialApp(
            home: Scaffold(
              body: LinkCard(
                session: _ViaService(),
                uri: Uri.parse("https://news.example/story"),
                whole: true,
                own: false,
                bubble: const Text("bubble"),
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await t.pump();
      }
    });
    check(asked).length.equals(1);
    check(find.text("Injected story")).findsOne();
  });

  group("the preview service", () {
    final base = Uri.parse("https://app.example/_preview/");
    final asked = <Uri>[];
    MockClient service(int status, Map<String, Object?> body) =>
        MockClient((r) async {
          asked.add(r.url);
          if (r.url.path == "/_preview/image/ico") {
            return http.Response.bytes([4, 5], 200);
          }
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
            "icon": "/_preview/image/ico",
          }),
          base,
          "https://t.example/x?utm_source=a",
        ))!;
        check(p.url).equals(Uri.parse("https://news.example/story"));
        check(p.title).equals("Story");
        check(p.removed).deepEquals(["utm_source"]);
        check(p.image).isNotNull().deepEquals([1, 2, 3]);
        check(p.icon).isNotNull().deepEquals([4, 5]);
        check(asked.first.queryParameters["url"])
            .equals("https://t.example/x?utm_source=a");
        check(asked.map((u) => u.host)).every((it) => it.equals("app.example"));
        check(asked.map((u) => u.path)).contains("/_preview/image/abc");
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
        check(p.lookalike).equals("androidauthority.com");
        check(p.title).isNull();
        check(asked.single.queryParameters["shown"])
            .equals("androidauthority.com");
      },
    );

    test("no preview and a refused link show no card", () async {
      for (final status in [404, 422]) {
        check(await fetchLinkPreview(service(status, {}), base, "https://a.b"))
            .isNull();
      }
      check(
        await fetchLinkPreview(
          service(200, {"final_url": "https://a.b"}),
          base,
          "https://a.b",
        ),
      ).isNull();
    });

    test(
      "an unreachable service is an error, so a later view asks again",
      () async {
        await check(fetchLinkPreview(service(502, {}), base, "https://a.b"))
            .throws<http.ClientException>();
      },
    );
  });
}

/// Asks the preview service through the client it is handed, as the live
/// session does.
class _ViaService extends MockLoom {
  @override
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  }) =>
      fetchLinkPreview(client, Uri.parse("https://app.example/_preview/"), url);
}

/// A short link the service followed to another site.
class _Redirecting extends MockLoom {
  @override
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  }) async => (
    url: Uri.parse("https://www.androidauthority.com/story-3742511/"),
    removed: const <String>[],
    lookalike: null,
    title: "Story",
    siteName: null,
    image: null,
    icon: null,
  );
}

/// A short link the service found landing on a lookalike of another site.
class _Lookalike extends MockLoom {
  @override
  Future<LinkPreview?> linkPreview({
    required http.Client client,
    required String url,
    String? shown,
  }) async => (
    url: Uri.parse("https://androidauth0rity-login.com/verify"),
    removed: const <String>[],
    lookalike: "androidauthority.com",
    title: null,
    siteName: null,
    image: null,
    icon: null,
  );
}
