#!/usr/bin/env bash
# Package both halves of the bridge under a URL tied to their exact bytes.
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
(
  cd ../app
  flutter_rust_bridge_codegen build-web --release --output "$stage" \
    --wasm-pack-rustflags '-C target-feature=+bulk-memory,+mutable-globals'
)
stem=rust_lib_loom_spike
files=("$stem.js" "${stem}_bg.wasm")
revision=$(cd "$stage/pkg" && sha256sum "${files[@]}" | sha256sum | cut -d' ' -f1)
flutter build web --release --wasm --dart-define="LOOM_CORE_REV=$revision"
# Flutter also copies any old local web/pkg. Never ship that accidental pair.
rm -rf build/web/pkg
mkdir -p "build/web/pkg/$revision"
for file in "${files[@]}"; do
  cp "$stage/pkg/$file" "build/web/pkg/$revision/$file"
done

# Both renderers must resolve their entrypoint from the same Flutter build.
cd build/web
app=$(sha256sum main.dart.* | sha256sum | cut -d' ' -f1)
mkdir -p "app/$app"
mv main.dart.* "app/$app/"
grep -Fq 'entrypointBaseUrl: "./"' flutter_bootstrap.js
sed -i "s|entrypointBaseUrl: \"./\"|entrypointBaseUrl: \"app/$app/\"|" flutter_bootstrap.js
# flutter.js.map describes the standalone loader, not the assembled bootstrap.
sed -i '/^\/\/# sourceMappingURL=flutter\.js\.map$/d' flutter_bootstrap.js
