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
passed=$(gh api "repos/PetalNet/loom-core/actions/workflows/web.yml/runs?head_sha=$revision&event=push&branch=main&status=success" --jq .total_count) ||
  refuse 'cannot read the Loom Web workflow runs; check gh auth'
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
site=dot14:/home/docker/loom-web/site/
# Inside the FHS build env (bubblewrap) a home-manager ~/.ssh/config, a
# Nix store symlink, looks owned by nobody, and ssh refuses to read it
# ("Bad owner or permissions"). Naming the config with -F skips that check
# and keeps the dot14 alias.
if [[ -z ${RSYNC_RSH:-} && -e $HOME/.ssh/config ]]; then
  export RSYNC_RSH="ssh -F $HOME/.ssh/config"
fi
# Keep the assets prior bootstrap versions still reference. Publish the
# bootstrap only after both renderer entrypoints and the Rust pair arrive.
rsync -a --exclude=/flutter_bootstrap.js --exclude=/index.html ./ "$site"
rsync -a flutter_bootstrap.js index.html "$site"
printf 'Deployed loom-web from main at %s\n' "$revision"
