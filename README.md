# loom-core (spike)

Is a Rust core on matrix-rust-sdk, exposed to Flutter through flutter_rust_bridge v2, a viable base for Loom? This repo is the spike that tests it.

- `core/` holds `loom-core`, a UI-agnostic facade over `matrix-sdk` 0.20.0 and `matrix-sdk-ui` 0.20.0. It covers SyncService/RoomListService on MSC4186, Timeline, E2EE (sqlite crypto store) and Beeper's email-code → JWT login. `core/examples/cli.rs` drives it headlessly.
- `app/` is the core's Flutter package, `loom_spike`, which `ui/` depends on. `app/rust/src/api/loom.rs` is the FRB 2.13.0 surface, and `app/lib/src/rust` holds its generated bindings. The spike's own Android app and screens are gone; `ui/` is the app.

## Phase 1 recommendation

Build fresh Flutter screens over `loom-core` and keep Matrix state, the crypto store and send operations in Rust. The CLI already exercises login, sync, recovery and encrypted send in one implementation. Reusing the fork's screen layer would pull in a second SDK model: 152 of 291 FluffyChat Dart files imported `package:matrix` in the Phase 0 audit. Port translations, theme pieces and UI-only widgets selectively. The separate `ui/` shell starts against mock data; a shell build alone does not exercise FRB.

Keep the FRB session handle thin. Replace full-list snapshots with an initial reset and incremental updates; unsubscribe from SDK timelines when their Flutter routes close. Before shipping, protect tokens and store keys with Android Keystore, initialize the Android platform TLS verifier, test pagination and restore across process death, and verify decryption of a controlled bridged chat. Native Matrix sends do not establish bridged-history decryption.

Use the Apache-2.0 Rust SDK directly. Element X Android is a reference for call patterns, not a source of AGPL code to copy.

| Responsibility | Verified in the spike | Phase 1 API (implemented, not yet exercised on two live devices) |
|---|---|---|
| Sliding sync and room lists | `matrix-sdk-ui` `SyncService` and its `RoomListService` | Forward the service's list changes; keep the forced Beeper MSC4186 endpoint. |
| Timelines and sends | SDK `Timeline` subscriptions, back-pagination, `send`, queue-backed local echo and send state | `timelineAction(roomId, itemId, action)` delegates edits, replies, reaction toggles, public/private read receipts and failed-message retry to the SDK. Use the opaque `TimelineEntry.id`, not the Matrix event ID. Entries expose the remote event ID, reply target, edited flag, reaction counts and read receipts. |
| Encryption, verification and recovery | `matrix-sdk` crypto store, SDK encryption sync, `recovery().recover`, backup/cross-signing and device trust status | `requestDeviceVerification` initiates SAS with another of the user's devices. Use the returned flow ID with `verificationState` and `verificationAction`; confirm only after the user compares all three decimals on both devices. No verification UI is included. |
| Push contents | No push receiver or push decryption in the spike | After starting sync, `resolveNotification(roomId, eventId)` reuses a single `matrix-sdk-ui` `NotificationClient` coordinated with that session's encryption sync. It returns a message preview (body may be absent), filtered, redacted or not found. Errors remain errors. Distributor registration, background delivery and display are separate. |

A local Matrix fixture verified the Phase 1 core's outbound edit, reply, reaction and public/private read-receipt requests against distinct event IDs. Notification lookup returned room, sender and body for a plaintext message, and `Redacted` for a redacted event. These checks did not use real devices or a push distributor.

**Android push:** use the UnifiedPush distributor to obtain the device endpoint, then register a Matrix HTTP pusher with that endpoint as its push key and `https://ntfy.petalcat.dev/_matrix/push/v1/notify` as the gateway URL. On 2026-12-02 gateway discovery returned HTTP 200 and `{"unifiedpush":{"gateway":"matrix"}}`. This confirms the gateway, not delivery: Phase 1 still needs a background-device notification and tap-to-room test. No separate PetalNet Matrix push server is required for this path.

## Verified (CLI, `core/examples/cli.rs`, 2026-12-02)

| Check | Result |
|---|---|
| Beeper login: `api.beeper.com/user/login` → emailed code → JWT → `org.matrix.login.jwt` | Works. Created a new device, `CFEKYKGUBS` ("Loom spike CLI"). |
| Simplified sliding sync (MSC4186) on matrix.beeper.com | Works. `/_matrix/client/unstable/org.matrix.simplified_msc3575/sync` returns 200 with lists, rooms and e2ee/to_device extensions, but `/versions` does **not** advertise it. It must be forced with `VersionBuilder::Unstable`, not discovery. The old MSC3575 proxy path returns 404. |
| SyncService + RoomListService | Running. The first room list arrived in about 1.6 s on a cold store, then about 0 ms on restore. |
| E2EE | `recover(recovery key)` → recovery Enabled, backup Enabled, cross-signing complete, device verified. Beeper shows the key as dash-separated groups, and the core normalises it. |
| Encrypted send | In the self-created encrypted room "Loom spike test" (`!Ah9euYKZdPywaPArjVu6jQ7pebMS3qX3O3qlX7hpQ7c`), the message went local echo → sent → remote echo. |
| Decrypting bridged (Google Chat) rooms | **Not verified.** The account currently has no bridged chats joined: `joined_rooms` is 2 personal rooms plus Beeper system rooms. |

## Verified on Android (2026-12-02)

On the x86-64 `loom-smoke` emulator, the release app signed in with an emailed code as a fresh device, enabled recovery, and restored its own session after restart. Android testing exposed a startup race: `SyncService::state()` only notifies subscribers of subsequent changes. Subscribe **before** `start()` and publish the service handle before forwarding states, or the UI can stay on “starting” while the SDK is already syncing.

With that fix, the app listed rooms, decrypted the CLI device's earlier test message, and sent “Android spike send via Rust” in the same test room. A separate Matrix client read back an `m.room.encrypted` event from Android device `WYLXLUQOIB` in the exact room. Both spike devices were logged out; each former token then received HTTP 401 `M_UNKNOWN_TOKEN`.

The first x64 release was **79,666,533 bytes** and took **18m47s** on a partially populated build cache. The subsequent arm64-targeted build took **27m59s** and produced **131,718,592 bytes**, including a stale 61,203,504-byte x64 Rust library from the same build directory. Do not use that number as a phone download estimate; use the clean, per-ABI CI artifacts. The tests exercised x64; arm64 compilation alone is not a phone runtime test.

The [Phase 1 CI job](https://github.com/PetalNet/loom-core/actions/runs/46983524712) built and signed both APKs on VM 116 in **39m59s** (**41m41s** including queue time). Its [APKs](https://github.com/PetalNet/loom-core/actions/runs/46983524712/artifacts/15665130664) are **72,533,732 bytes** for arm64 and **81,929,944 bytes** for x64. Each downloaded APK passed release-certificate verification and contains only the named ABI. The x64 APK installed and cold-launched to the Beeper email-code screen on `emulator-5582`; that final smoke test did not create another device.

## Build

loom-web deploys itself. On main, `ci.yml`'s `web` job uploads and attests the built site; a timer on .14 pulls the newest one whose web build, analyzer and tests passed, verifies the attestation came from that run on this repository's main, and swaps it in with one symlink rename (#292, PetalNet/petalnet-infra `scripts/loom-web-deploy`, which also has the rollback command). Nobody builds or copies a site by hand.

The browser's Rust console defaults to warnings and errors. Reload with `?debug=1` for Loom diagnostics. For Matrix SDK INFO logs (including every sync), opt in with `?debugRust=1`. Remove the parameters and reload to return to WARN. The same Rust filter applies to both Flutter renderers.

- CI and the `.137` FHS shell use Flutter 3.50.1 (Dart 3.14.0), NDK 28.2.13676358 and rustup. `app/rust/rust-toolchain.toml` selects Rust 1.100.1 and the cross targets. No native-assets experiment flag is necessary.
- The repository is one pub workspace (root `pubspec.yaml`): run `flutter pub get` once from the root or any member; `app`, `ui` and `ui/packages/loom_conversations` share the root `pubspec.lock`.
- `cargo install flutter_rust_bridge_codegen@2.13.0`. Then `cd app && flutter_rust_bridge_codegen generate` after editing `rust/src/api/`.
- `cd ui && bash tool/build_apk.sh android-x64` builds a release APK for the emulator. Use `android-arm64` for phones. `ui/tool/build_web.sh` builds the web release.
- Rust is built by `app/hook/build.dart`, the FRB 2.13.0 `--integration-backend native-assets` hook. Flutter invokes it when building `ui/`, which depends on `loom_spike`. No Cargokit, Gradle Rust plugin, cargo-ndk, generated API change or custom Dart loader is required. On hosts with multiple NDKs, set `ANDROID_NDK_HOME` to the pinned NDK so Flutter's hook compiler matches Gradle's `ndkVersion`. The locked Rust builder uses the app's minimum Android API (24) with the NDK's Clang wrappers.
- TLS: reqwest 0.13 defaults to rustls-platform-verifier, which needs a JNI init on Android. The spike avoids that by trusting the bundled `webpki-root-certs` only. Phase 1 should do the JNI init instead, which is the Element X approach.

## Gotchas

- With FRB, keep opaque types thin (`Arc<LoomClient>`) and their methods `&self`. An auto-opaque type is an `RwLock`, and holding it across `.await` serialises calls.
- All matrix-sdk work runs on the core's own tokio runtime (`loom_core::runtime()`).
- The session token is stored in plaintext `session.json` in the app's private directory. That is spike-only; Phase 1 should use Android Keystore.
