#!/usr/bin/env bash
# Opens temporary public Quick Tunnels to the synthetic responder only.
set -euo pipefail
source "$(dirname "$0")/common.sh"
if test "${1:-}" != --allow-public-test || test "$#" != 1; then
  echo 'Usage: run-tunnel.sh --allow-public-test' >&2
  echo 'This temporarily exposes only the synthetic fixture response through Quick Tunnels.' >&2
  exit 2
fi
for tool in curl getent; do command -v "$tool" >/dev/null; done
for binary in cloudflared-official cloudflared-fixed; do
  test -x "$WORK_DIR/bin/$binary" || { echo 'Run build-cloudflared.sh first.' >&2; exit 2; }
done
trap cleanup EXIT
start_origin
openssl_controls
for variant in official fixed legacy; do
  binary="$WORK_DIR/bin/cloudflared-fixed"
  debug=tlssigalgscert=0
  expected=200
  if test "$variant" = official; then binary="$WORK_DIR/bin/cloudflared-official"; debug=''; expected=502; fi
  if test "$variant" = legacy; then debug=tlssigalgscert=1; expected=502; fi
  env GODEBUG="$debug" "$binary" --no-autoupdate tunnel --no-prechecks --protocol http2 \
    --url "https://127.0.0.1:$ORIGIN_PORT" --origin-server-name origin.example.test \
    --origin-ca-pool "$RUN_DIR/certs/root.pem" --metrics 127.0.0.1:0 --loglevel info \
    >"$RUN_DIR/tunnel-$variant.log" 2>&1 &
  TUNNEL_PID=$!
  ready=0
  for ((i=0; i<40; i++)); do
    if grep -q 'Registered tunnel connection' "$RUN_DIR/tunnel-$variant.log"; then ready=1; break; fi
    kill -0 "$TUNNEL_PID" 2>/dev/null || break
    sleep 1
  done
  test "$ready" = 1 || { echo 'Quick Tunnel did not become ready; see the private run log.' >&2; exit 1; }
  url=$(sed -nE 's/.*(https:\/\/[a-zA-Z0-9-]+\.trycloudflare\.com).*/\1/p' "$RUN_DIR/tunnel-$variant.log" | head -1)
  test -n "$url"
  # Wait only for temporary edge-route propagation, never retry an origin 502.
  authority=${url#https://}
  edge_ip=$(getent ahostsv4 trycloudflare.com | awk 'NR==1 {print $1}')
  test -n "$edge_ip"
  for ((attempt=0; attempt<12; attempt++)); do
    status=$(curl --resolve "$authority:443:$edge_ip" --max-time 10 -sS -w '%{http_code}' \
      -o "$RUN_DIR/body-$variant.txt" "$url/")
    test "$status" = 530 || break
    sleep 5
  done
  kill "$TUNNEL_PID" 2>/dev/null || true
  wait "$TUNNEL_PID" 2>/dev/null || true
  TUNNEL_PID=''
  test "$status" = "$expected" || { echo "FAIL $variant: HTTP $status, expected $expected" >&2; exit 1; }
  if test "$variant" = fixed; then
    test "$(cat "$RUN_DIR/body-$variant.txt")" = mldsa-origin-repro-ok
  else
    grep -q 'remote error: tls: handshake failure' "$RUN_DIR/tunnel-$variant.log"
  fi
  printf 'PASS cloudflared -> Kestrel: %s HTTP %s\n' "$variant" "$status"
done
printf 'Direct tunnel checks complete. Raw local-only output: %s\n' "$RUN_DIR"
