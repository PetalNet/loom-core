# Loom UI (Android and web)

A Flutter client of the sibling Rust SDK binding. Launch restores the stored device session or shows sign-in: a Matrix password on any homeserver (default `https://mx.petalcat.dev`), or on Android Beeper's emailed code. **Explore offline preview** opens fictional people and bridge routes without an account. In preview, **Settings → Preview sign-in**, an example address and `123456` exercise the code screen without sending email. Live requests do send email. Device verification reads device trust and backup state; recovery submits a key to the SDK, not a simulated verification ceremony.

Use JDK 21 (required by the Android lint tooling), the NDK and Rust Android targets from `app/`. Run `flutter pub get` and `flutter analyze` from the repository root, `flutter test` from `ui/`, then `LOOM_JDK21=/path/to/jdk-21 tool/build_apk.sh android-arm64,android-x64`. The script refuses any other JDK: on JDK 17 (the lab FHS env's default) AGP 9.3's release lint crashes in whichever plugin it analyses first with `NoSuchMethodError: List.removeLast()`. It also defaults `CARGO_BUILD_JOBS` to 2; on a shared runner, also cap Gradle (`org.gradle.workers.max=2`, `-Xmx2g`) and don't run it alongside another Rust build. The APK uses the debug signing key for sideloading only.

For signed arm64 updates from `main`, see [public F-Droid delivery and importer installation](../tool/fdroid/README.md).

## Web

The web build runs the same Rust core (matrix-rust-sdk through flutter_rust_bridge) compiled to `wasm32-unknown-unknown`; there is no separate Dart Matrix client.

- **Core on wasm** (`core/Cargo.toml`): matrix-sdk with `indexeddb` and `js` instead of `bundled-sqlite`, the browser's fetch and TLS instead of rustls roots, no tokio runtime (tasks run on the page's event loop through `matrix_sdk_common::executor`). The session record lives in localStorage; each login gets its own IndexedDB store name. matrix-sdk's errors are not `Send` on wasm, so `SdkResult::sdk()` keeps their message. Beeper email login is native-only (api.beeper.com does not allow browser CORS).
- **Release build:** run `tool/build_web.sh` from `ui/`. It runs wasm-pack in release mode through FRB, then builds Flutter with the hash of that JS/wasm pair. Do not deploy a hand-copied `web/pkg`. The core deliberately uses single-threaded wasm: FRB's threaded flags switch wasm-bindgen-futures to an executor that lets IndexedDB auto-commit mid-transaction. No bridge API here uses the worker pool, and this app does not require COOP/COEP.
- **CI and deploy:** `.github/workflows/web.yml` analyzes, tests and builds the web release on a GitHub-hosted runner for every main push and pull request, so it never waits on the self-hosted Android build. On main it uploads that build with a provenance attestation, and .14 deploys the newest green one by itself (#292); the Android workflow and F-Droid are not involved.
- **Publish order:** copy `build/web/pkg/` and `build/web/app/` first, without `--delete`. Then publish the remaining files, bootstrap last. Revalidate HTML and bootstrap; only `/pkg/<hash>/` and `/app/<hash>/` are immutable. Keep the previous two releases' hashed directories and the pre-versioning release's root `main.dart.*` and `/pkg/rust_lib_loom_spike*` for open tabs. Do not apply `rsync --delete` to the site root.
- **Layout.** At 840 dp and wider the app is list-detail (layout D): a 384 dp tonal sidebar, square and flush, holding the phone inbox, draggable between 320 and 560 dp, with the conversation flat beside it and bubbles capped at 480 px. Narrower windows get the phone UI, so resizing a desktop browser tests the mobile layout.

## State, caching and tests

- Widgets use flutter_hooks with hooks_riverpod; providers use riverpod_generator. Collections in provider state are fast_immutable_collections (`IList`, `ISet`).
- **Offline cache:** `RoomList` and `Timeline` use Riverpod's `persist` with `PrefsStorage` (SharedPreferences, localStorage on the web) for 14 days, so the inbox and the last 60 events of each opened room paint before sync. The preview session is never persisted.
- **Reload:** `/room/<encoded room ID>` identifies the selected chat; `/settings` opens settings. Serve `index.html` for these paths (not for missing assets). On web the saved account ID selects the Riverpod cache before Rust initializes. After the first frame the SDK restores its IndexedDB stores and resumes v3 sync from its saved token. The inbox uses SDK latest events and does not backfill rooms. Room text drafts and reply targets stay on this device, keyed by account and room; Matrix thread pages and threaded sends are not exposed.
- **Mutations:** sends (`sendMessage`, keyed by session and room) and edits (`editMessage`, keyed by item) are Riverpod `Mutation`s. A route with a send in flight refuses a second submit; a failed send is never replayed.
- **Times:** `Ago` labels watch `nowProvider(Tick)`, a wall-clock-aligned tick per bucket: every second under 30 s, every 5 s to a minute, every minute to an hour, then local midnight (clock time, Yesterday, weekday). From a week on the label is a locale date (year only outside the current year) and never ticks. Off-screen labels dispose their tick.
- Tests use package:checks and flutter_checks (`check(finder).findsOne()`); flutter_checks builds on legacy_checks to wrap flutter_test's matchers.

## Lints

The repository is one pub workspace: the root `pubspec.yaml` lists `app`, `ui` and `ui/packages/loom_conversations`, which share the root `pubspec.lock` and `.dart_tool`. Dependency overrides go in the root `pubspec.yaml`.

The root `analysis_options.yaml` covers all three; a workspace loads analyzer plugins only from there. It starts from Eli's PSDTools/app config (8f6f157) on very_good_analysis 11.1. riverpod_lint 3 and flutter_hooks_lint_plugin 0.8 (`exhaustive_keys`, `rules_of_hooks`) run as analysis_server_plugins inside `flutter analyze` (no custom_lint). A hook whose keys are deliberately incomplete says why and names them with `// ignore_keys: a, b`. Changes from his file:

- Removed `one_member_abstracts: false` and `unnecessary_await_in_return: false`: both rules are deprecated in Dart 3.14, and configuring them is itself a warning.
- Removed `omit_obvious_property_types`: it is now incompatible with VGA's `type_annotate_public_apis`, and the analyzer reports the conflict.
- Replaced `plugins: [custom_lint]` with `plugins: riverpod_lint: ^3.2.0`.
- Added `strict-casts`, `strict-inference` and `strict-raw-types`.
- Turned off `public_member_api_docs`: this is an app, not a package.
- Kept his double quotes, relative imports, trailing commas and the other extra rules.

## Interface for the core

- `lib/live.dart` initializes FRB, uses the app-private support directory and delegates `LoomSession` to the generated Rust handle. `dto.dart` directly exports the generated room, timeline and security DTOs. `lib/mock.dart` implements the same interface for offline tests and preview.
- `lib/loom.dart`: `snapshots` translates each current core snapshot to a list splice; `applyEdits` applies ordered splices before person projection. Phase 1 can replace the snapshot adapter with Reset/insert/remove/update translations.
- `lib/providers.dart`: one Riverpod scope owns restore, session replacement, preferences, sync and room snapshots. Contacts and inbox rows share the room list. A merged conversation watches one timeline per explicit room ID; navigation reuses those streams until the session changes. Releasing the Dart subscriptions does not yet stop the Rust tasks. Send state belongs to the selected room and only an explicit submit calls the core. After changing provider signatures, run `dart run build_runner build` and commit the generated Dart.
- `PeopleBook` is **not** an FRB contract. It maps a stable contact ID to `(roomId, network, handle)` routes, kind, pin and folder. Preview merges room previews and unread counts and interleaves timelines by timestamp. On live sessions each room ID stays distinct until core exposes identity and bridge metadata. Media drafts are local only. Text goes through `sendText(roomId:,body:)`; tapbacks use `timelineAction` with the original room and timeline item ID. Live read status comes from other readers in `readBy`, never a guessed timestamp. Device comparison uses the core's request, state and action APIs. Only the explicit **All three match** button can confirm the SDK's three numbers.

The six pins sit below the status bar. The floating 44 dp controls open the account, switch between Chats, Channels and Agents, open full-screen search, or start a new chat. Archive and Low are search filters. Network preferences are local to this device and user. Notification preferences are stored for a future push consumer; this shell does not deliver push alerts.

## UI sources and licences

- **Ported:** [OpenBubbles Flutter, descended from BlueBubbles](https://github.com/OpenBubbles/openbubbles-app/tree/eed1b6332efbb17adbf5ebfa2263ad770169f75e), **Apache-2.0**. The iOS-skin `TailClipper`, `TextBubble`, `MessageHolder`, `TimestampSeparator`, `DeliveredIndicator`, `ReactionClipper`, `Reaction`, `ConversationTextField`, and `CupertinoConversationTile` supply the presentation. `third_party/openbubbles/` contains the upstream LICENSE, Loom’s attribution NOTICE (no upstream project NOTICE exists at that revision), and six upstream tapback glyphs. Licence and notice ship in the APK. This is not a port of the Kotlin Play build.
- Conversation uses 20 dp arcs and a tucked corner to end a group. Both bubble bodies sit 16 dp from the edge with 13 × 9 dp padding, a 40 dp minimum height and 15 sp text. Inbox rows have 48 dp avatars, an 80 dp minimum height and 72 dp pinned avatars. Screen transitions and press scales respect reduced motion.
- **Not copied:** [FluffyChat](https://github.com/krille-chan/fluffychat), **AGPL-3.0**; Loom-core has no declared project licence. [flyerhq/flutter_chat_ui](https://github.com/flyerhq/flutter_chat_ui), **Apache-2.0**, was optional and not imported; the list uses Flutter’s `ListView.builder` and the upstream OpenBubbles grouping rules.
- **Reference only:** [Element X Android](https://github.com/element-hq/element-x-android), **AGPL-3.0**; Beeper Android and the OpenBubbles Play listing (store screenshots; no assets copied); Parker’s [iMessage Chat Builder](https://www.figma.com/design/0aaHmGRk63Hy4YVGHw2tEB/?node-id=686-3378) (design resource, no reuse licence verified). Figma exposed only a canvas thumbnail, not measurable node geometry. No Figma assets were imported.

All interface text uses [Schibsted Grotesk](https://github.com/schibsted/schibsted-grotesk/tree/d485f61f105e1b3935f4d21dfb4d371359798603/fonts/ttf). The bundled static 400/500/600/700 faces include TrueType hinting; the previous variable asset did not. Counts, timestamps and verification codes request tabular digits. Text respects the device’s text scaler. IBM Plex Mono is reserved for code blocks, not currently rendered in the shell. Both fonts ship locally under the OFL; no runtime font downloads.

The three-column Shared media preview uses the same scikit-image source as the avatars, plus NASA’s public-domain astronaut and Hubble field and the CC0 brick and grass samples. These fixtures belong to specific preview contacts; they are never presented as live Matrix history or device photos.

The Discord and Google Chat marks come from the Loom design lab; the Matrix and Element marks are from Simple Icons. These identify services only. Fictional photo avatars crop [scikit-image v0.25.2 example photos](https://github.com/scikit-image/scikit-image/blob/v0.25.2/skimage/data/_fetchers.py): Chelsea (Stefan van der Walt, CC0), camera (Lav Varshney, CC0), coffee (Rachel Michetti, CC0), and DSCOVR launch (SpaceX, public domain). Other contacts use initials. No reference screenshots ship in the APK.
