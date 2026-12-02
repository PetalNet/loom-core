# loom-core (spike)

Is a Rust core on matrix-rust-sdk, exposed to Flutter through flutter_rust_bridge v2, a viable base for Loom? This repo is the spike that tests it.

- `core/` holds `loom-core`, a UI-agnostic facade over `matrix-sdk` 0.20.0 and `matrix-sdk-ui` 0.20.0. It covers SyncService/RoomListService on MSC4186, Timeline, E2EE (sqlite crypto store) and Beeper's email-code → JWT login. `core/examples/cli.rs` drives it headlessly.
- `app/` is a minimal Flutter Android app (`dev.petalnet.loom_spike`). `app/rust/src/api/loom.rs` is the FRB 2.13.0 surface, and `lib/main.dart` has the login, room list and room pages.

## Verified (CLI, `core/examples/cli.rs`, 2026-12-02)

| Check | Result |
|---|---|
| Beeper login: `api.beeper.com/user/login` → emailed code → JWT → `org.matrix.login.jwt` | Works. Created a new device, `CFEKYKGUBS` ("Loom spike CLI"). |
| Simplified sliding sync (MSC4186) on matrix.beeper.com | Works. `/_matrix/client/unstable/org.matrix.simplified_msc3575/sync` returns 200 with lists, rooms and e2ee/to_device extensions, but `/versions` does **not** advertise it. It must be forced with `VersionBuilder::Unstable`, not discovery. The old MSC3575 proxy path returns 404. |
| SyncService + RoomListService | Running. The first room list arrived in about 1.6 s on a cold store, then about 0 ms on restore. |
| E2EE | `recover(recovery key)` → recovery Enabled, backup Enabled, cross-signing complete, device verified. Beeper shows the key as dash-separated groups, and the core normalises it. |
| Encrypted send | In the self-created encrypted room "Loom spike test" (`!Ah9euYKZdPywaPArjVu6jQ7pebMS3qX3O3qlX7hpQ7c`), the message went local echo → sent → remote echo. |
| Decrypting bridged (Google Chat) rooms | **Not verified.** The account currently has no bridged chats joined: `joined_rooms` is 2 personal rooms plus Beeper system rooms. |

## Build

- Runs on .137 inside `~/toolchains/fhs-env/bin/loom-android-fhs -c '…'` with rustup stable 1.100, NDK 28.2.13676358 and Flutter 3.50.1.
- `cargo install flutter_rust_bridge_codegen@2.13.0`. Then `cd app && flutter_rust_bridge_codegen generate` after editing `rust/src/api/`.
- `cd app && flutter build apk --release --target-platform android-x64` builds for the emulator. Use `android-arm64` for phones.
- Cargokit cross-compiles by itself. You need `ndkVersion` pinned in `android/app/build.gradle.kts`; cargo-ndk is not needed.
- TLS: reqwest 0.13 defaults to rustls-platform-verifier, which needs a JNI init on Android. The spike avoids that by trusting the bundled `webpki-root-certs` only. Phase 1 should do the JNI init instead, which is the Element X approach.

## Gotchas

- With FRB, keep opaque types thin (`Arc<LoomClient>`) and their methods `&self`. An auto-opaque type is an `RwLock`, and holding it across `.await` serialises calls.
- All matrix-sdk work runs on the core's own tokio runtime (`loom_core::runtime()`).
- The session token is stored in plaintext `session.json` in the app's private directory. That is spike-only; Phase 1 should use Android Keystore.
- In the spike UI, the composer only appears in rooms whose name starts with "Loom spike", so it can't post to real chats.
