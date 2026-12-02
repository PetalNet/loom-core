# Loom Android UI preview

A standalone Flutter application. Opens on a populated, local-only inbox. The people icon opens New chat and its settings action. Use **Settings → Preview sign-in**, any example email address, and `123456` to exercise the login flow. No email, Matrix traffic, recovery keys, or persistent sessions. Appearance, haptics and messages reset on restart.

From `ui/`, run `flutter pub get`, `flutter analyze`, `flutter test`, then `flutter build apk --release --target-platform android-arm64,android-x64`. The APK uses the debug signing key for sideloading only. No Rust toolchain is needed for this shell.

## Interface for the core

- `lib/mock.dart`: local implementations of `beeperRequestCode`, `beeperLogin`, `restoreSession` and `LoomSession`. Signatures follow `app/lib/src/rust/api/loom.dart`, including named parameters and `BigInt` timestamps and unread counts. `dto.dart` mirrors the three generated value types. At integration, import the generated session and DTOs instead of the stand-ins, initialize FRB, and supply the real app data directory. Keep mocks for offline UI tests.
- `lib/loom.dart`: `snapshots` translates each current core snapshot to a list splice; `applyEdits` applies ordered splices before person projection. Phase 1 can replace the snapshot adapter with Reset/insert/remove/update translations. Disposing the timeline subscription cancels every constituent room subscription.
- `PeopleBook` is **not** an FRB contract. It supplies explicit contact ID → `(roomId, network, handle)` mappings, kind, pin, and folder. It merges the latest preview and unread totals from `rooms()` and interleaves `timeline(roomId:)` events by timestamp. Composer invokes exactly one `sendText(roomId:,body:)`. No name-based merges. Production must supply identity and bridge metadata, read receipts and unknown-room handling separately; the current book covers the fixture rooms only.

The inbox uses a 48 dp title bar with search and contacts, a sticky chip strip, and three pins that scroll off with the list. Pin previews wrap to two lines; selecting a pin opens the same merged timeline as a search result. The people icon also starts new conversations, leaving timestamps unobstructed. The Play Store OpenBubbles layout is the reference for the single-line composer and the small tail on the last bubble in a group; this overrides the earlier no-tail treatment. The preview keeps Loom’s Geist, near-black surface, network-tinted unread counts and outgoing `#2d6cf6`.

Geist is bundled under the included SIL OFL. The Discord and Google Chat marks come from the Loom design lab; the Matrix and Element marks are from Simple Icons. These identify services only. Fictional contacts use generated initials, never portrait JPEGs.
