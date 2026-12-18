#!/usr/bin/env bash
# Two loopback-only listeners, one at a time. No public tunnel or Go build.
set -euo pipefail
source "$(dirname "$0")/common.sh"
for policy in default hybrid-only; do
  (
    trap cleanup EXIT
    start_origin "$policy"
    openssl_controls
    check_x25519_control "$policy"
  )
done
