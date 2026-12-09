#!/usr/bin/env bash
# Package both halves of the bridge under a URL tied to their exact bytes.
set -euo pipefail
cd "$(dirname "$0")/.."
stem=rust_lib_loom_spike
files=("$stem.js" "${stem}_bg.wasm")
# LOOM_CORE_PKG names a directory for the core's wasm pair. CI restores it
# from cache when nothing the core builds from has changed, and then nothing
# here compiles Rust; otherwise the pair is built and left there for caching.
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
pkg=${LOOM_CORE_PKG:-$stage/out}
if [[ -s $pkg/${files[0]} && -s $pkg/${files[1]} ]]; then
  echo "Reusing the core's wasm from $pkg"
else
  export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
  # Thin LTO makes the wasm both slower to build and larger to download (on
  # an M-series Mac: core rebuild 59 s vs 33 s, gzip 10.6 MB vs 9.1 MB after
  # wasm-opt -O1). Android's .so keeps the release profile in Cargo.toml.
  export CARGO_PROFILE_RELEASE_LTO=false CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
  (
    cd ../app
    flutter_rust_bridge_codegen build-web --release --output "$stage" \
      --wasm-pack-rustup-toolchain "${LOOM_WASM_TOOLCHAIN:-nightly}" \
      --wasm-pack-rustflags '-C target-feature=+bulk-memory,+mutable-globals'
  )
  mkdir -p "$pkg"
  for file in "${files[@]}"; do cp "$stage/pkg/$file" "$pkg/"; done
fi
revision=$(cd "$pkg" && sha256sum "${files[@]}" | sha256sum | cut -d' ' -f1)
# Bake in which build this is (#10): Settings › About shows it and the app
# compares the commit with the deployed /version.json. The version counts
# first parents, as the Android release does. Source maps ride along under
# the versioned path, so a console stack from the live site maps back to
# Dart; browsers fetch them only for devtools.
n=$(git rev-list --first-parent --count HEAD)
flutter build web --release --wasm --source-maps --dart-define="LOOM_CORE_REV=$revision" \
  --build-name "0.1.$n" --build-number "$n" --dart-define="GIT_SHA=$(git rev-parse HEAD)"
# Flutter also copies any old local web/pkg. Never ship that accidental pair.
rm -rf build/web/pkg
mkdir -p "build/web/pkg/$revision"
for file in "${files[@]}"; do
  cp "$pkg/$file" "build/web/pkg/$revision/$file"
done

# Both renderers must resolve their entrypoint from the same Flutter build.
cd build/web
app=$(sha256sum main.dart.* | sha256sum | cut -d' ' -f1)
mkdir -p "app/$app"
mv main.dart.* "app/$app/"
grep -Fq 'entrypointBaseUrl: "./"' flutter_bootstrap.js
sed -i "s|entrypointBaseUrl: \"./\"|entrypointBaseUrl: \"app/$app/\"|" flutter_bootstrap.js
# Let the page start compiling the core before Dart asks for it (#13).
grep -Fq '<meta name="loom-core" content="">' index.html
sed -i "s|<meta name=\"loom-core\" content=\"\">|<meta name=\"loom-core\" content=\"pkg/$revision/$stem\">|" index.html
# flutter.js.map describes the standalone loader, not the assembled bootstrap.
sed -i '/^\/\/# sourceMappingURL=flutter\.js\.map$/d' flutter_bootstrap.js
