#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
with_caddy=${1:-}
test -z "$with_caddy" || test "$with_caddy" = --with-caddy || { echo 'Usage: run-local.sh [--with-caddy]' >&2; exit 2; }
client="$WORK_DIR/bin/go-client"
test -x "$client" || { echo 'Run build-cloudflared.sh first to build the diagnostic Go client.' >&2; exit 2; }
trap cleanup EXIT
start_origin
openssl_controls
env GODEBUG=tlssigalgscert=0 "$client" -url "https://127.0.0.1:$ORIGIN_PORT/" \
  -ca "$RUN_DIR/certs/root.pem" >"$RUN_DIR/client-fixed.json"
if env GODEBUG=tlssigalgscert=1 "$client" -url "https://127.0.0.1:$ORIGIN_PORT/" \
  -ca "$RUN_DIR/certs/root.pem" >"$RUN_DIR/client-legacy.json"; then
  echo 'FAIL: legacy-mode handshake unexpectedly succeeded.' >&2; exit 1
fi
grep -q 'handshake failure' "$RUN_DIR/client-legacy.json"
if env GODEBUG=tlssigalgscert=0 "$client" -url "https://127.0.0.1:$ORIGIN_PORT/" \
  -ca "$RUN_DIR/certs/wrong-root.pem" >"$RUN_DIR/client-wrong-ca.json"; then
  echo 'FAIL: an unrelated CA unexpectedly verified the server.' >&2; exit 1
fi
grep -q 'unknown authority' "$RUN_DIR/client-wrong-ca.json"
printf 'PASS Go client: fixed=200; legacy=handshake failure; wrong CA=rejected.\n'

if test "$with_caddy" = --with-caddy; then
  command -v curl >/dev/null
  for variant in valid wrong-ca; do
    ca=root.pem
    expected=200
    if test "$variant" = wrong-ca; then ca=wrong-root.pem; expected=502; fi
    CADDY_ID=$(docker run -d --network host --read-only --tmpfs /tmp --cpus=0.5 --memory=256m \
      --user "$(id -u):$(id -g)" -e XDG_CONFIG_HOME=/tmp -e XDG_DATA_HOME=/tmp \
      -e ORIGIN_PORT="$ORIGIN_PORT" -e CADDY_PORT="$CADDY_PORT" -e CA_FILE="/work/certs/$ca" \
      -v "$ROOT/repro/Caddyfile:/etc/caddy/Caddyfile:ro" -v "$RUN_DIR:/work:ro" \
      --entrypoint caddy "$CADDY_IMAGE" run --config /etc/caddy/Caddyfile --adapter caddyfile)
    ready=0
    for ((i=0; i<20; i++)); do
      if docker logs "$CADDY_ID" 2>&1 | grep -q 'serving initial configuration'; then ready=1; break; fi
      sleep 1
    done
    test "$ready" = 1 || { docker logs "$CADDY_ID"; exit 1; }
    status=$(curl --max-time 10 -sS -o "$RUN_DIR/caddy-$variant-body.txt" -w '%{http_code}' "http://127.0.0.1:$CADDY_PORT/")
    docker logs "$CADDY_ID" >"$RUN_DIR/caddy-$variant.log" 2>&1
    test "$status" = "$expected"
    if test "$variant" = valid; then
      test "$(cat "$RUN_DIR/caddy-$variant-body.txt")" = mldsa-origin-repro-ok
    else
      grep -q 'unknown authority' "$RUN_DIR/caddy-$variant.log"
    fi
    docker rm -f "$CADDY_ID" >/dev/null
    CADDY_ID=''
    printf 'PASS optional Caddy control: %s=%s\n' "$variant" "$status"
  done
fi
printf 'Local checks complete. Raw local-only output: %s\n' "$RUN_DIR"
