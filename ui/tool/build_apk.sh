#!/usr/bin/env bash
# Release APK. AGP 9.3's lint needs JDK 21 (on 17 it crashes with
# NoSuchMethodError: List.removeLast()), so this takes JDK 21 from
# LOOM_JDK21 or JAVA_HOME and refuses anything else. CARGO_BUILD_JOBS
# defaults to 2 so the Rust core's release build fits on shared runners.
# Usage: tool/build_apk.sh [target platforms, default android-arm64] [Flutter build flags...]
set -euo pipefail
cd "$(dirname "$0")/.."

JAVA_HOME=${LOOM_JDK21:-${JAVA_HOME:-}}
if [[ -z $JAVA_HOME ]]; then
  # PATH may point at a wrapper. Ask the JVM rather than resolving its symlink.
  JAVA_HOME=$(java -XshowSettings:properties -version 2>&1 | sed -n 's/^ *java.home = //p')
fi
[[ -n $JAVA_HOME && -x $JAVA_HOME/bin/javac ]] || { echo 'Set LOOM_JDK21 to a JDK 21 home.' >&2; exit 1; }
export JAVA_HOME PATH="$JAVA_HOME/bin:$PATH"
version=$("$JAVA_HOME/bin/java" -version 2>&1 | sed -n 's/.*version "\([0-9]*\).*/\1/p')
if [[ "$version" != 21 ]]; then
  echo "Need JDK 21 for Android lint; got '${version:-none}'. Set LOOM_JDK21 to a JDK 21 home." >&2
  exit 1
fi
export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"

platforms=${1:-android-arm64}
if (($#)); then shift; fi
# Bake in which commit this is (#10), shown in Settings › About.
flutter build apk --release --target-platform "$platforms" \
  --dart-define="GIT_SHA=$(git rev-parse HEAD 2>/dev/null || true)" "$@"
