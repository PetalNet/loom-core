#!/usr/bin/env bash
# Run on the build host inside the Flutter/Rust build environment.
set -euo pipefail

refuse() { printf 'Refusing loom-web deploy: %s\n' "$*" >&2; exit 1; }
cd "$(git rev-parse --show-toplevel)"
branch=$(git symbolic-ref -q --short HEAD) || refuse 'detached HEAD; check out main'
[[ $branch == main ]] || refuse "branch is $branch, not main"
changes=$(git status --porcelain --untracked-files=all)
[[ -z $changes ]] || refuse 'main checkout is dirty'
revision=$(git rev-parse HEAD)
# The web build and tests (web.yml) gate a deploy; the Android build does not.
# GitHub's run search can lag a passed run by a few seconds, so ask up to
# three times before refusing.
for try in 1 2 3; do
  passed=$(gh api "repos/PetalNet/loom-core/actions/workflows/web.yml/runs?head_sha=$revision&event=push&branch=main&status=success" --jq .total_count) ||
    refuse 'cannot read the Loom Web workflow runs; check gh auth'
  [[ $passed -gt 0 ]] && break
  [[ $try -lt 3 ]] && sleep 5
done
[[ $passed -gt 0 ]] || refuse "the Loom Web workflow has not passed on main for $revision"

# Pin the repository as well as the branch. Build from a fresh checkout so
# ignored Flutter output or Rust glue from another branch cannot be shipped.
# Rust embeds source paths in wasm, so keep the absolute build path stable.
stage="$HOME/.cache/loom-web-deploy"
mkdir -p "$stage"
exec 9>"$stage/lock"
flock -n 9 || refuse 'another deploy is running'
mkdir "$stage/source" || refuse "inspect the leftover build at $stage/source"
trap 'rm -rf "$stage/source"' EXIT
git clone --quiet --single-branch --branch main https://github.com/PetalNet/loom-core.git "$stage/source"
cd "$stage/source"
git merge-base --is-ancestor "$revision" origin/main || refuse "$revision is not on published main"
git reset --quiet --hard "$revision"
[[ -x ui/tool/build_web.sh ]] || refuse "no web release builder on main at $revision"
ui/tool/build_web.sh
cd ui/build/web
[[ -s flutter_bootstrap.js && -s index.html ]] || refuse 'incomplete web build'
# Say what is live (#10): the commit and the digests the bootstrap loads.
# Like the bootstrap, it sits at the root, which the site serves no-cache.
app=$(grep -o 'app/[0-9a-f]\{64\}' flutter_bootstrap.js | head -1)
pkg=$(cd pkg && ls)
[[ -n $app && $pkg =~ ^[0-9a-f]{64}$ ]] || refuse 'cannot find the app and core digests'
printf '{"commit": "%s", "app": "%s", "core": "%s", "built": "%s"}\n' \
  "$revision" "${app#app/}" "$pkg" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > version.json
# Loom's service worker (tool/loom_sw.js): this release's commit and the
# files an offline reload needs first. Its own fetches add whatever else the
# page loads (assets, splash, other renderers) once seen.
python3 - "$revision" "${app}" "pkg/$pkg" "$stage/source/tool/loom_sw.js" <<'PY'
import json, pathlib, sys
revision, app, pkg, template = sys.argv[1:]
files = [p for d in (app, pkg) for p in sorted(pathlib.Path(d).iterdir()) if p.suffix != ".map"]
files += sorted(p for p in pathlib.Path("canvaskit").glob("skwasm*") if p.suffix in (".js", ".wasm"))
files += sorted(p for p in pathlib.Path("splash").iterdir() if p.is_file())
files += [pathlib.Path("assets", n) for n in ("FontManifest.json", "AssetManifest.bin", "AssetManifest.bin.json")]
fonts = json.loads(pathlib.Path("assets/FontManifest.json").read_text())
files += [pathlib.Path("assets", a["asset"]) for f in fonts for a in f["fonts"]]
missing = [str(p) for p in files if not p.is_file()]
if missing:
    sys.exit(f"precache files missing: {missing}")
urls = ["/", "/flutter_bootstrap.js"] + ["/" + p.as_posix() for p in files]
text = pathlib.Path(template).read_text()
assert "__LOOM_RELEASE__" in text and "__LOOM_PRECACHE__" in text
pathlib.Path("sw.js").write_text(text.replace("__LOOM_RELEASE__", revision).replace("__LOOM_PRECACHE__", json.dumps(urls, indent=1)))
PY
site=dot14:/home/docker/loom-web/site/
# Keep the assets prior bootstrap versions still reference. Publish the
# bootstrap only after both renderer entrypoints and the Rust pair arrive.
rsync -a --exclude=/flutter_bootstrap.js --exclude=/index.html --exclude=/version.json --exclude=/sw.js ./ "$site"
rsync -a flutter_bootstrap.js index.html version.json sw.js "$site"
printf 'Deployed loom-web from main at %s\n' "$revision"
