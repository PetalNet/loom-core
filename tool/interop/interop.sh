#!/bin/sh
# Loom against a real homeserver, on this computer only. See README.md.
#
#   interop.sh up [--no-presence]   start Synapse and wait for it
#   interop.sh run [section...]     run the checks (all of them by default)
#   interop.sh logs                 the server's log
#   interop.sh down                 stop the server and delete its data
#
# INTEROP_NATIVE=1 runs Synapse as a process of its own instead of in Docker.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
out=$here/target
mkdir -p "$out"
# Everything the second client is built from stays in target/.
export GOPATH="$out/go" GOMODCACHE="$out/gomod" GOCACHE="$out/gocache" GOFLAGS=-modcacherw GOTOOLCHAIN=local
native=${INTEROP_NATIVE:-}
presence=true

port() {
  # One port for as long as the server's data lives, so that a restart finds
  # the signed-in devices again.
  [ -s "$out/port" ] || node -e '
    const s = require("net").createServer().listen(0, "127.0.0.1", () => {
      console.log(s.address().port); s.close(); });' > "$out/port"
  cat "$out/port"
}

new_secret() {
  # Only for whoever may read this folder, and gone with `down`.
  rm -f "$out/secret"
  (umask 077 && node -p 'require("crypto").randomBytes(32).toString("hex")' > "$out/secret")
}

compose() {
  INTEROP_SECRET=$(cat "$out/secret" 2>/dev/null || echo none) \
    INTEROP_PORT=$(port) INTEROP_CONFIG=$(cat "$here/homeserver.yaml") INTEROP_PRESENCE=$presence \
    docker compose -f "$here/compose.yaml" "$@"
}

native_down() {
  [ -s "$out/pid" ] || return 0
  pid=$(cat "$out/pid")
  # Only ever the process started here: the number may be another's by now.
  case $(ps -o command= -p "$pid" 2>/dev/null) in
    *"$out/homeserver.yaml"*)
      kill "$pid"
      while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done ;;
  esac
  rm -f "$out/pid"
}

native_up() {
  native_down
  synapse=$out/synapse/bin/python
  [ -x "$synapse" ] || { echo "no Synapse in $out/synapse, see README.md" >&2; exit 1; }
  mkdir -p "$out/data"
  rm -f "$out/homeserver.yaml"
  (umask 077 && : > "$out/homeserver.yaml")
  sed -e "s#/data#$out/data#" -e "s/port: 8008/port: $(port)/" -e 's/0\.0\.0\.0/127.0.0.1/' \
    "$here/homeserver.yaml" >> "$out/homeserver.yaml"
  echo "presence: { enabled: $presence }" >> "$out/homeserver.yaml"
  echo "registration_shared_secret: $(cat "$out/secret")" >> "$out/homeserver.yaml"
  "$synapse" -m synapse.app.homeserver -c "$out/homeserver.yaml" --generate-keys
  nohup "$synapse" -m synapse.app.homeserver -c "$out/homeserver.yaml" >> "$out/synapse.log" 2>&1 &
  pid=$!
  echo "$pid" > "$out/pid"
  # What Docker's memory limit does.
  (while rss=$(ps -o rss= -p "$pid") && [ -n "$rss" ]; do
    if [ "$rss" -gt 1048576 ]; then
      echo "over 1 GB of memory, stopped" >> "$out/synapse.log"
      kill "$pid"
    fi
    sleep 5
  done) > /dev/null 2>&1 &
}

up() {
  [ "${1:-}" = --no-presence ] && presence=false
  new_secret
  if [ -n "$native" ]; then native_up; else compose up -d --force-recreate --quiet-pull; fi
  url=http://127.0.0.1:$(port)
  for _ in $(seq 60); do
    if curl -fsS "$url/_matrix/client/versions" > /dev/null 2>&1; then
      echo "Synapse is at $url, presence $presence"
      return
    fi
    sleep 1
  done
  logs | tail -40
  echo "Synapse did not start" >&2
  exit 1
}

logs() { if [ -n "$native" ]; then cat "$out/synapse.log"; else compose logs synapse; fi; }

case "${1:-}" in
  up) shift; up "$@" ;;
  run)
    shift
    (cd "$here/mate" && go build -o "$out/mate" .)
    export INTEROP_URL="http://127.0.0.1:$(port)" INTEROP_DIR="$out"
    INTEROP_SECRET=$(cat "$out/secret") && export INTEROP_SECRET
    # INTEROP_CARGO: another way to call cargo, as from a build queue.
    ${INTEROP_CARGO:-cargo} run --locked -p loom-core --example interop -- "$@"
    ;;
  logs) logs ;;
  down)
    if [ -n "$native" ]; then native_down; else compose down --volumes --remove-orphans; fi
    rm -rf "$out/port" "$out/secret" "$out/data" "$out/devices" "$out/homeserver.yaml" "$out/synapse.log"
    ;;
  *) sed -n '2,10s/^# \{0,1\}//p' "$0"; exit 2 ;;
esac
