# Public Android delivery

`ci.yml` (which replaced `android.yml` on 2026-12-09) builds the arm64 and x64 APKs in its `android` job. On `main`, once its `analyze` and `test` jobs pass, the `sign` job signs the arm64 split with the existing `LOOM_KEYSTORE_*` secrets (alias `loom`), verifies it, and uploads `loom-ui-arm64-v8a.apk` in **`loom-ui-arm64-v8a-attempt-N`**. A main Android build that has started always finishes, and a burst of merges builds only the newest; the importer passes over runs whose Android build was skipped. The importer reads both workflows: `android.yml` runs keep their run numbers and `--first-run`, and `ci.yml` runs (ledger keys `ci.yml:N`) come after all of them. A rerun cannot overwrite an earlier attempt's artifact. No store credentials, SSH access or index signing keys belong in Actions. The importer on dot14 reads every page of workflow run metadata and imports each validated `main` **push** from `PetalNet/loom-core`; a manual run can test the build but cannot publish.

Each poll processes runs in workflow-run-number order. It waits behind unfinished pushes and revisits failed ones in case a retry succeeds. A late successful retry can add its older version to the repo (or archive, according to F-Droid's retention policy) without replacing the newest update. The importer records each push only after `fdroid update` succeeds and it verifies the index. Later polls skip already recorded runs, even when their attempt number changes.

For `n = git rev-list --first-parent --count <built SHA>`, Flutter receives `--build-name 0.1.$n --build-number $n`; the arm64 split adds 2000. At `561a69e`, `n=32`, matching the existing `0.1.32`/`2032`. Preserve `main`'s first-parent history. Retrying the same commit is not a new release: the importer rejects different bytes at an already indexed code. Fix forward with a new main commit; never rotate the APK key to resolve a version conflict. The self-hosted builder needs JDK 21; set the **repository variable** `LOOM_JDK21` to the builder's JDK home if its default isn't 21 (not the dot14 path).

## Operator installation (once, after review)

1. Run local checks from the repo root:

   ```sh
   python3 -B -m unittest discover -v -s tool/fdroid
   bash -n ui/tool/build_apk.sh
   git diff --check
   ```

2. Wait for the first successful push build with the new artifact. On dot14, use the **existing public repo owner's account and HOME**, not root, the private app-store account, or a CI-provided script. Confirm `gh` has read access to private Actions artifacts and the *public* repo is locally served from `/home/docker/fdroid/repo`. The importer assumes a working signed `fdroid update` there, existing Loom metadata, a readable v2 index, and `repo/` on the same filesystem as its parent. Do not run `fdroid init`, change the keystore, or use the private `/store/repo` sync. Coordinate any other writer to this public index with the importer's exclusive `flock` on `/home/docker/fdroid/.loom-ui-import.lock`.

   ```sh
   cd /home/docker/fdroid
   gh auth status --hostname github.com
   test -x .venv/bin/fdroid && test -x /home/docker/jdk21/bin/java
   tools=/home/docker/android-sdk/build-tools/35.0.0
   test -r "$tools/lib/apksigner.jar" && test -x "$tools/aapt"
   jq -e '.packages["dev.petalnet.loom_ui_shell"].versions | map(.manifest.versionCode) | max >= 2032' repo/index-v2.json
   ```

   Review `metadata/dev.petalnet.loom_ui_shell.yml`: keep its signing-key pin and description. If `CurrentVersionCode`/`CurrentVersion` explicitly pin the bootstrap release, resolve that pin before enabling unattended updates; this importer does not rewrite metadata.

3. Copy **only** `tool/fdroid/import_loom.py` from the reviewed revision to a stable location outside the served directory. As the same account (set `reviewed` to the transferred file's absolute path):

   ```sh
   install -Dm644 "$reviewed" /home/docker/fdroid/bin/import_loom.py
   # Identify the FIRST main push containing the new workflow (including failed
   # attempts). Use its workflow run number, NOT its run ID or APK build number.
   gh run list -R PetalNet/loom-core -w android.yml -b main -e push --json number,headSha,url   # --first-run stays android.yml's
   python3 /home/docker/fdroid/bin/import_loom.py import-pending --first-run "$FIRST_RUN" --check
   ```

   Set `FIRST_RUN` to the number you identified; keep that same number for every invocation. This explicitly excludes earlier spike-only successes that had no UI artifact. `--check` downloads and verifies outstanding releases without placing APKs, running `fdroid update` or advancing state. It takes the lock and removes temporary files on exit. Check the reported run SHAs, packages, codes and hashes before enabling writes.

4. Run once **without `--check`** to publish. It verifies the APK signature and sole certificate (`0b8713556240e67f618d1b3fb260ea21e7061c82c95a1f874891e4c591def87c`), package ID, manifest version name/code and sole ABI before linking the file without overwriting. It then runs the existing `.venv/bin/fdroid update` and checks the indexed code and hash before recording success. Repeating a completed run skips the download and update. If indexing fails, inspect stderr and rerun after fixing the cause; don't delete a previously published APK or edit the state to force success.

5. Check **client-visible** delivery. Refresh the public F-Droid repo on a phone with `0.1.32` installed and confirm it offers and installs an update **without uninstalling**. Confirm the app launches and retains its session. Compare the entry in the served index to the logged hash and version; check that metadata hasn't pinned the suggested version to `2032`:

   ```sh
   curl -fsS https://fdroid.petalcat.dev/repo/index-v2.json |
     jq '.packages["dev.petalnet.loom_ui_shell"].versions[] | {version: .manifest.versionName, code: .manifest.versionCode, sha256: .file.sha256}'
   adb shell dumpsys package dev.petalnet.loom_ui_shell | grep -E 'version(Code|Name)='
   ```

6. For recurring delivery, add this entry to the **same account's** crontab (ensure cron's `PATH` includes `gh` and `python3`, its HOME resolves the existing `gh` credentials, and cron mail or logs are monitored):

   ```cron
   # Replace NUMBER with the numeric FIRST_RUN from installation.
   */15 * * * * python3 /home/docker/fdroid/bin/import_loom.py import-pending --first-run NUMBER
   ```

   Do not auto-update the installed importer from the artifact. Keep `.loom-ui-import.json` with store backups. An expired/missing artifact from a release-enabled successful push stops import: rerun **that original push run** to recreate the artifact before GitHub prunes the run. A different push does not repair the gap. Monitor failures and keep the polling interval well inside the artifact retention window. To pause delivery, remove the cron entry; no store or client key changes are needed.
