#!/usr/bin/env bash
# Shared by the Linux reproduction commands; no machine-specific configuration.
set -euo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
source "$ROOT/repro/pins.env"
WORK_DIR=${REPRO_WORK_DIR:-"$ROOT/.work"}
mkdir -p "$WORK_DIR"
WORK_DIR=$(cd "$WORK_DIR" && pwd)
ORIGIN_PORT=${ORIGIN_PORT:-28443}
CADDY_PORT=${CADDY_PORT:-28080}
ORIGIN_ID=''
CADDY_ID=''
TUNNEL_PID=''
RUN_DIR=''

require_linux() {
  test "$(uname -s)" = Linux || { echo 'Run this command on Linux.' >&2; exit 2; }
  test "$(uname -m)" = x86_64 || { echo 'The pinned binaries target Linux x86-64.' >&2; exit 2; }
}

download() {
  local url=$1 destination=$2 checksum=$3
  if ! test -f "$destination"; then
    curl -q --fail --location --retry 2 --connect-timeout 15 --max-time 300 "$url" -o "$destination.partial"
    printf '%s  %s\n' "$checksum" "$destination.partial" | sha256sum -c -
    mv "$destination.partial" "$destination"
  fi
  printf '%s  %s\n' "$checksum" "$destination" | sha256sum -c -
}

cleanup() {
  if test -n "$TUNNEL_PID"; then
    kill "$TUNNEL_PID" 2>/dev/null || true
    wait "$TUNNEL_PID" 2>/dev/null || true
  fi
  if test -n "$CADDY_ID"; then docker rm -f "$CADDY_ID" >/dev/null 2>&1 || true; fi
  if test -n "$ORIGIN_ID"; then
    docker logs "$ORIGIN_ID" >"$RUN_DIR/origin.log" 2>&1 || true
    docker rm -f "$ORIGIN_ID" >/dev/null 2>&1 || true
  fi
}

start_origin() {
  require_linux
  local openssl_options=()
  case "${1:-default}" in
    default) ;;
    hybrid-only)
      local config="$ROOT/repro/kestrel/pqonly.cnf"
      test -r "$config" || { echo 'Missing Kestrel OpenSSL configuration.' >&2; return 1; }
      openssl_options=(-v "$config:/etc/pqonly.cnf:ro" -e OPENSSL_CONF=/etc/pqonly.cnf)
      ;;
    *) echo 'Unknown Kestrel group policy.' >&2; return 2 ;;
  esac
  command -v docker >/dev/null
  command -v timeout >/dev/null
  if ! test -f "$WORK_DIR/publish/Origin.dll"; then bash "$ROOT/repro/scripts/build-origin.sh"; fi
  mkdir -p "$WORK_DIR/runs"
  RUN_DIR=$(mktemp -d "$WORK_DIR/runs/test-XXXXXXXX")
  mkdir "$RUN_DIR/certs"
  # Docker refuses to bind an occupied port. Existing containers are never removed.
  ORIGIN_ID=$(docker run -d --label org.example.mldsa-repro=true --read-only --tmpfs /tmp \
    "${openssl_options[@]}" \
    --cpus=1 --memory=512m --user "$(id -u):$(id -g)" \
    -e DOTNET_CLI_HOME=/tmp -e REPRO_CERT_DIR=/work/certs \
    -p "127.0.0.1:$ORIGIN_PORT:8443" -v "$WORK_DIR/publish:/app:ro" -v "$RUN_DIR:/work" \
    --entrypoint dotnet "$DOTNET_IMAGE" /app/Origin.dll)
  local ready=0
  for ((i=0; i<30; i++)); do
    if docker logs "$ORIGIN_ID" 2>&1 | grep -q ORIGIN_READY; then ready=1; break; fi
    sleep 1
  done
  test "$ready" = 1 || { docker logs "$ORIGIN_ID"; return 1; }
}

openssl_controls() {
  timeout 10 docker exec -i -e OPENSSL_CONF= "$ORIGIN_ID" openssl s_client \
    -connect 127.0.0.1:8443 -servername origin.example.test -verify_hostname origin.example.test \
    -verify_return_error -CAfile /work/certs/root.pem -groups X25519MLKEM768 \
    -sigalgs mldsa65 -tls1_3 -brief </dev/null >"$RUN_DIR/openssl-mldsa.log" 2>&1
  grep -q 'Signature type: mldsa65' "$RUN_DIR/openssl-mldsa.log"
  grep -q 'Verification: OK' "$RUN_DIR/openssl-mldsa.log"
  local status=0
  timeout 10 docker exec -i -e OPENSSL_CONF= "$ORIGIN_ID" openssl s_client \
    -connect 127.0.0.1:8443 -servername origin.example.test -verify_return_error \
    -CAfile /work/certs/root.pem -sigalgs rsa_pss_rsae_sha256 -tls1_3 -brief \
    </dev/null >"$RUN_DIR/openssl-rsa-only.log" 2>&1 || status=$?
  test "$status" -ne 0
  grep -q 'alert handshake failure' "$RUN_DIR/openssl-rsa-only.log"
  printf 'PASS OpenSSL: verified ML-DSA succeeds; RSA-only signatures are rejected.\n'
}

# Keep ML-DSA authentication constant and change only the client's group.
# An empty OPENSSL_CONF keeps the server policy out of the test client.
check_x25519_control() {
  local policy=$1 status=0 log="$RUN_DIR/openssl-x25519.log"
  timeout 10 docker exec -i -e OPENSSL_CONF= "$ORIGIN_ID" openssl s_client \
    -connect 127.0.0.1:8443 -servername origin.example.test -verify_hostname origin.example.test \
    -verify_return_error -CAfile /work/certs/root.pem -groups X25519 \
    -sigalgs mldsa65 -tls1_3 -brief </dev/null >"$log" 2>&1 || status=$?
  if [[ $policy == hybrid-only ]]; then
    if (( status == 0 )) || ! grep -q 'alert handshake failure' "$log"; then
      echo 'FAIL hybrid-only Kestrel: expected a TLS handshake rejection for X25519 alone.' >&2
      return 1
    fi
    echo 'PASS hybrid-only Kestrel rejected X25519 alone.'
  else
    if (( status != 0 )) || ! grep -q 'Verification: OK' "$log" || ! grep -q 'Signature type: mldsa65' "$log"; then
      echo 'FAIL default Kestrel: expected a verified ML-DSA-65 handshake with X25519.' >&2
      return 1
    fi
    echo 'PASS default Kestrel accepted X25519 alone with ML-DSA-65 authentication.'
  fi
}
