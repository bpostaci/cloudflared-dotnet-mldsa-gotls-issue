#!/usr/bin/env bash
# Opens temporary public Quick Tunnels to the synthetic responder only.
set -euo pipefail
source "$(dirname "$0")/common.sh"
usage() {
  echo 'Usage: run-tunnel.sh --allow-public-test [--release-only | --pq [--kestrel-hybrid-only]]' >&2
  echo 'This temporarily exposes only the synthetic fixture response through Quick Tunnels.' >&2
  exit 2
}
[[ ${1:-} == --allow-public-test ]] || usage
shift
group_policy=default
case $# in
  0) ;;
  1) [[ $1 == --release-only || $1 == --pq ]] || usage ;;
  2) [[ $1 == --pq && $2 == --kestrel-hybrid-only ]] || usage
     group_policy=hybrid-only ;;
  *) usage ;;
esac
pq_flags=()
if [[ ${1:-} == --pq ]]; then
  pq_flags=(--pq --proxy-keepalive-timeout 2s)
fi
require_linux
for tool in curl getent cmp sha256sum; do command -v "$tool" >/dev/null; done
if (( $# > 0 )); then
  variants=(release)
  mkdir -p "$WORK_DIR/bin"
  release="$WORK_DIR/bin/cloudflared-$CLOUDFLARED_RETEST_VERSION"
  download "https://github.com/cloudflare/cloudflared/releases/download/$CLOUDFLARED_RETEST_VERSION/cloudflared-linux-amd64" \
    "$release" "$CLOUDFLARED_RETEST_SHA256"
  chmod 700 "$release"
else
  variants=(official fixed legacy)
  for binary in cloudflared-official cloudflared-fixed; do
    test -x "$WORK_DIR/bin/$binary" || { echo 'Run build-cloudflared.sh first.' >&2; exit 2; }
  done
fi

read_metrics() {
  curl -q -fsS --noproxy '*' --max-time 5 "http://$metrics" >"$RUN_DIR/$1.metrics"
  if (( ${#pq_flags[@]} )); then
    # The metric identifies the Edge leaf key and group, not the origin handshake.
    awk '
      /^cloudflared_tunnel_connection_tls_info\{/ && $NF == 1 {
        active++
        if ($0 !~ /key_exchange="X25519MLKEM768"/ || $0 !~ /signature_algorithm="ML-DSA-44"/) bad++
      }
      END { exit (active == 0 || bad > 0) }
    ' "$RUN_DIR/$1.metrics" || {
      echo 'FAIL: expected X25519MLKEM768 and an ML-DSA-44 leaf on every active Edge connection.' >&2
      return 1
    }
    echo "PASS Edge ($1): X25519MLKEM768 and ML-DSA-44 leaf."
  fi
}

trap cleanup EXIT
start_origin "$group_policy"
openssl_controls
if (( ${#pq_flags[@]} )); then check_x25519_control "$group_policy"; fi
mkdir "$RUN_DIR/home"
for variant in "${variants[@]}"; do
  binary="$WORK_DIR/bin/cloudflared-fixed"
  settings=()
  expected=200
  requests=1
  case "$variant" in
    release) binary="$release"; requests=2 ;;
    official) binary="$WORK_DIR/bin/cloudflared-official"; expected=502 ;;
    fixed) settings=(GODEBUG=tlssigalgscert=0) ;;
    legacy) settings=(GODEBUG=tlssigalgscert=1); expected=502 ;;
  esac
  # Start with a clean environment so the official binaries inherit no TLS overrides.
  env -i HOME="$RUN_DIR/home" PATH="$PATH" "${settings[@]}" "$binary" --no-autoupdate tunnel --no-prechecks --protocol http2 \
    "${pq_flags[@]}" \
    --url "https://127.0.0.1:$ORIGIN_PORT" --origin-server-name origin.example.test \
    --origin-ca-pool "$RUN_DIR/certs/root.pem" --metrics 127.0.0.1:0 --loglevel info \
    >"$RUN_DIR/tunnel-$variant.log" 2>&1 &
  TUNNEL_PID=$!
  ready=0
  for ((i=0; i<60; i++)); do
    if grep -q 'Registered tunnel connection' "$RUN_DIR/tunnel-$variant.log"; then ready=1; break; fi
    kill -0 "$TUNNEL_PID" 2>/dev/null || break
    sleep 1
  done
  test "$ready" = 1 || { echo 'Quick Tunnel did not become ready; see the private run log.' >&2; exit 1; }
  url=$(sed -nE 's/.*(https:\/\/[a-zA-Z0-9-]+\.trycloudflare\.com).*/\1/p' "$RUN_DIR/tunnel-$variant.log" | grep -Ev '//(api|www)\.' | head -1)
  test -n "$url"
  authority=${url#https://}
  if [[ $variant == release ]]; then
    metrics=$(grep -Eo '127[.]0[.]0[.]1:[0-9]+/metrics' "$RUN_DIR/tunnel-$variant.log" | head -1)
    test -n "$metrics" || { echo 'Missing connector metrics endpoint.' >&2; exit 1; }
    read_metrics before
    grep -qx 'cloudflared_tunnel_total_requests 0' "$RUN_DIR/before.metrics"
  fi

  # Wait for the actual temporary name. A 502 is a test result and is never retried.
  echo "Waiting for $variant Quick Tunnel DNS and routing (up to 10 minutes)..."
  deadline=$((SECONDS + 600))
  n=1
  while (( n <= requests )); do
    (( SECONDS < deadline )) || { echo 'Quick Tunnel DNS or routing timed out.' >&2; exit 1; }
    kill -0 "$TUNNEL_PID" 2>/dev/null || { echo 'Connector stopped unexpectedly.' >&2; exit 1; }
    if ! timeout 10 getent ahostsv4 "$authority" >/dev/null; then sleep 6; continue; fi
    body="$RUN_DIR/body-$variant-$n.txt"
    headers="$RUN_DIR/headers-$variant-$n.txt"
    status=$(curl -q --noproxy '*' --max-time 20 -sS -w '%{http_code}' -H 'Cache-Control: no-cache' \
      -D "$headers" -o "$body" "$url/?check=$n-$RANDOM" 2>"$RUN_DIR/curl-$variant-$n.log") || {
      echo 'HTTPS transport error. See the private run log.' >&2; exit 1
    }
    if [[ $status == 530 ]] && grep -Eq '(^|[^0-9])1016([^0-9]|$)' "$body"; then sleep 10; continue; fi
    test "$status" = "$expected" || { echo "FAIL $variant: HTTP $status, expected $expected" >&2; exit 1; }
    if [[ $status == 200 ]]; then
      printf 'mldsa-origin-repro-ok\n' | cmp - "$body"
      grep -qi '^cf-ray:' "$headers"
    else
      grep -q 'remote error: tls: handshake failure' "$RUN_DIR/tunnel-$variant.log"
    fi
    printf 'PASS cloudflared -> Kestrel: %s GET %d HTTP %s\n' "$variant" "$n" "$status"
    # Give the two-second origin idle timeout a chance to expire between GETs.
    if (( ${#pq_flags[@]} && n == 1 )); then sleep 5; fi
    n=$((n+1))
  done
  if [[ $variant == release ]]; then
    read_metrics after
    grep -qx 'cloudflared_tunnel_total_requests 2' "$RUN_DIR/after.metrics"
    grep -qx 'cloudflared_tunnel_response_by_code{status_code="200"} 2' "$RUN_DIR/after.metrics"
    echo "PASS $CLOUDFLARED_RETEST_VERSION: connector recorded two HTTP 200 responses."
  fi
  kill "$TUNNEL_PID" 2>/dev/null || true
  wait "$TUNNEL_PID" 2>/dev/null || true
  TUNNEL_PID=''
done
printf 'Direct tunnel checks complete. Raw local-only output: %s\n' "$RUN_DIR"
