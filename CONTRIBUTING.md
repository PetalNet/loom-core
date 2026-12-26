# Working on Loom

Open a pull request against `main`. CI runs the analyzer, tests, Rust checks and
the web and Android builds. Please run `flutter analyze` and the tests below
before you submit.

## House rules

These apply to every change, whoever or whatever writes it.

- **One component for one job.** Reuse the component that already does it.
  Never build a second chat screen, sheet, tile style or menu beside the first.
- **If it cannot work, hide it.** Do not show a control greyed out, and do not
  show a feature the network, account or device cannot carry.
- **One way in.** No duplicate entry points to the same page or action.
- **Every animation is frame perfect.** Elements that change together move
  together, nothing pops or jumps, and reduced motion is respected. Model chat
  interactions on OpenBubbles, then make them livelier. [`docs/motion.md`](docs/motion.md)
  says what that means, with the springs, durations and curves to use.
- **Material 3 on Android and the web.** Apple platforms get native Liquid
  Glass later.
- **No snackbars or toasts.** Report a result where it happened.
- **Icons before words.** Prefer a crisp icon to a wordy label where it reads
  clearly, and keep chats visually clean for everyone.
- **Security is never behind a mode.** Encryption and verification state is
  shown to everyone, not only in an advanced or developer setting.
- **Made-up people only.** See the note under [Setup and checks](#setup-and-checks).

### Web and Android stay in step

A feature ships on both the web and Android in the same change. Where a
platform cannot do it (no microphone permission model, no background
delivery, no system share target and the like), say so in the change and hide
the control there; do not leave a control that does nothing. A change that
lands on one platform only names the issue that tracks the other.

## Repository layout

| Path | Contents |
|---|---|
| [`core/`](core/) | `loom-core`, a UI-agnostic Rust facade over `matrix-sdk` and `matrix-sdk-ui`: sync, room lists, timelines, encryption and login. `core/examples/cli.rs` drives it headlessly. The same directory is the Flutter package that binds it through [flutter_rust_bridge](https://github.com/fzyzcjy/flutter_rust_bridge) v2: the bridge API lives in `core/rust/src/api/`, and generated Dart bindings are in `core/lib/src/rust/`. |
| [`vendor/`](vendor/) | Third-party crates with Loom's patches, applied through `[patch.crates-io]` in the root `Cargo.toml`. |
| [`ui/`](ui/) | The Loom app for Android and the web. See [`ui/README.md`](ui/README.md) for its architecture, state management and design notes. |
| [`tool/`](tool/) | Build and release tooling, including the F-Droid importer. |
| [`docs/`](docs/) | Design and engineering notes: how the [Channels tab](docs/channels.md) and [threads](docs/threads.md) work, how [things move](docs/motion.md), how [drafts](docs/drafts.md) sync and the [format proposed for them](docs/draft-sync-msc.md), and the original [architecture spike report](docs/spike-report.md). |

## Building from source

### Requirements

- Flutter 3.50.1 (Dart 3.14.0)
- Rust via [rustup](https://rustup.rs/); `core/rust/rust-toolchain.toml` pins
  the toolchain (1.100.1) and cross-compilation targets
- For the Rust tests: [cargo-nextest](https://nexte.st/docs/installation/pre-built-binaries/)
- For Android: Android NDK 28.2.13676358 and JDK 21
- For the web: [wasm-pack](https://wasm-bindgen.github.io/wasm-pack/) 0.15.2
- `flutter_rust_bridge_codegen` 2.13.0, only if you change the bridge API:

  ```bash
  cargo install --locked flutter_rust_bridge_codegen --version 2.13.0
  ```

### Setup and checks

The repository is a single pub workspace, so one `flutter pub get` covers
`core/`, `ui/` and `ui/packages/loom_conversations`. The Rust crates `core/`,
`core/rust/` and `preview/` are a single Cargo workspace; the lockfile, patches
and release profiles are at the root.

```bash
flutter pub get
```

```bash
flutter analyze
```

```bash
cd ui && flutter test
```

```bash
cd core && cargo fmt --check && cargo clippy --locked --workspace --all-targets -- -D warnings && cargo nextest run --locked
```

Use made-up people, messages, numbers and addresses in tests, fixtures, goldens,
screenshots and issues. Never copy them from a real account, even a first name.

### Run the app

Rust is compiled automatically by Flutter's native-assets build hook
(`core/hook/build.dart`) whenever you build `ui/`; no separate Rust step is
needed.

```bash
cd ui && flutter run
```

### Release builds

Android (use `android-x64` for an emulator; set `LOOM_JDK21` if JDK 21 is not
your default):

```bash
cd ui && dart tool/build_apk.dart android-arm64
```

Web (always use the script; it builds the wasm core and the Flutter site as a
matched pair):

```bash
cd ui && dart tool/build_web.dart
```

Both scripts produce the same files from any checkout of a commit, given the
tool versions above. CI builds each release once and doesn't check this. After
changing how releases are built, build the same commit in two checkouts and
compare them with `diff -r`. Two things still depend on the machine: the `.zst`
files on its zstd version, and an APK's signature on its key.

Locally built APKs use the debug signing key and are for sideloading only.
To try a change without touching the Loom you use, add `--test-app`: it builds
"Loom Test", a separate app with its own data and sign-in. A pull request that
changes the Android app has one in its CI run's `unsigned-apk-arm64` artifact:

```bash
gh run download <run> -n unsigned-apk-arm64 && adb install app-arm64-v8a-release.apk
```

Each CI run signs with a new debug key, so uninstall the last Loom Test first.

On machines with several NDKs installed, set `ANDROID_NDK_HOME` to the pinned
version.

### Changing the bridge API

After editing `core/rust/src/api/`, regenerate the Dart bindings:

```bash
cd core && flutter_rust_bridge_codegen generate
```

After changing Riverpod providers or Freezed classes in `ui/`, regenerate and
commit the generated code:

```bash
cd ui && dart run build_runner build
```

Generated Dart includes Freezed's copies of doc comments, so changing even a
comment can make it out of date. CI's `analyze` job fails when it is, and a
stale file on `main` holds a release back until it is regenerated.

### Debugging the web build

The browser console shows Rust warnings and errors by default. Add `?debug=1`
to the URL for Loom diagnostics, or `?debugRust=1` for matrix-sdk INFO logs
(including every sync request). Remove the parameter and reload to return to
the default.

### Error reports

Loom can send error reports to a GlitchTip (or any Sentry-compatible) server.
They are off until someone turns on **Settings › About › Send error
reports**, and a build has that setting only if it was given an address:

```bash
LOOM_REPORT_DSN=https://<key>@<host>/<project> dart tool/build_web.dart
```

`tool/build_apk.dart` reads the same variable. CI sets it from the
`LOOM_REPORT_DSN` secret, so local builds and forks have no reports at all.

A report holds the type of a Dart error and its stack, or the module, file
and line of a Rust warning, error or panic, with the app version and the
platform. It never holds the text of an error or log line, which is where
messages, names, Matrix and room IDs and keys would be, so there is nothing to
scrub. Keep it that way: add to a report only what is compiled into the app
(`ui/lib/src/shared/error_reports.dart`, `core/src/faults.rs`). Each fault is
sent once a run, at most 30 a run. Stacks from the web build are not mapped
back to source yet.

### Load times of the web build

Every main build reports how fast it loads: the CI run's summary has a "Load
report" with the cold and warm time to the first screen, the requests each
load makes and the bytes transferred, and the numbers are kept in the run's
`load-report` artifact. The budgets are a cold load under 5 s and a warm
reload of about 0.2 s, never over 0.5 s. They are only reported.

Each time is a mean with its standard error, such as `0.61 s ± 4 ms`: the mean
of very many loads would be within one standard error of this one about two
times in three, and within two about 19 times in 20. A single load can't say
how far off it is, so its error is `unknown`. The first load of each kind after
Chrome starts is slower, cold often by more than half, and is left out. Loads
in one launch of Chrome are alike in ways the next launch's are not, so the
runner starts Chrome several times and takes the error from how much the
launches differ. The two builds are always timed on the same runner, because runners
differ from each other by far more than any error shown.

The `load-report` job also loads the last main build that passed, in turn with
the new one, and gives the change in percent with its error. It fails when the
new build is over 10% slower even at the low end of that error (one-sided
95%), cold or warm. So a slowdown of a little over 10% can pass, and so can
several small ones in a row: read the change, not only the result. A build that
is plainly fast enough is done after 6 launches; one in doubt gets 12.

How much it catches depends on the runner's noise. In simulations with warm
loads that vary by 12%, as they did in CI, and some much slower ones, a warm
reload that is 20% slower fails the job 80% of the time if a launch favours one
build by 6%, and 58% if by 12%. How much launches do so in CI has not been
measured. Cold loads vary less, so a slowdown there is caught more often. A
build that is no slower failed at most about 1 time in 5,000.

- **Somebody has to look at the job.** A failure turns it red and leaves the
  run green, so nobody is told. It doesn't hold back the Android release or
  Pages, though a release waits for the run, this job included, to finish.
- Later builds are still compared with the last one that passed, so the job
  stays red until the load is fast again. A slowdown that is meant to stay is
  accepted once that build expires, after 14 days.
- The first build with this check has nothing to be compared with, and passes.
  After that, a build whose predecessor can't be found or fetched, or is still
  being checked, passes with a warning, but later ones are not compared with
  it. If no build passes the check for 14 days, it starts over with the next
  one. When the very first run with the check has no accepted build, its
  successors have nothing to be compared with until then, unless that whole run
  goes green with its build accepted: run its `load-report` job again if that
  one failed, and any other job that did. If another job can't pass on that
  commit, only the 14 days help.

The runner has no account, so its loads end on the sign-in screen. To time a
signed-in inbox, or a deployed site, run the same tool yourself (Node 22 or
newer, and Chrome):

```bash
node tool/load_report.mjs --site ui/build/web                     # a local build
node tool/load_report.mjs --url https://loom.example/ --profile ~/loom-perf
node tool/load_report.mjs --site ui/build/web --baseline ../before --launches 10   # two builds
```

`--profile` keeps Chrome's profile in that folder. Sign in once by opening
the site in Chrome started with `--user-data-dir` set to the same folder;
later runs measure that session.

## Architecture

Matrix state, the crypto store and all send operations live in Rust; the
Flutter layer is a thin client over the core. Highlights:

- All matrix-sdk work runs on the core's own Tokio runtime on native
  platforms, and on the page's event loop on the web.
- On the web, the same core compiles to `wasm32-unknown-unknown`, using
  IndexedDB for storage and the browser's fetch and TLS. There is no separate
  Dart Matrix client.
- Beeper's simplified sliding sync endpoint is not advertised in `/versions`,
  so the core forces MSC4186 rather than relying on discovery.
- Android push uses a UnifiedPush distributor and a Matrix HTTP pusher; no
  dedicated push server is required.

[`ui/README.md`](ui/README.md) covers the app's internals, and
[`docs/spike-report.md`](docs/spike-report.md) records the original
evaluation of this stack.

