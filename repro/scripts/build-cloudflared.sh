#!/usr/bin/env bash
# Build pinned upstream sources on Linux x86-64. Does not install a service.
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_linux
for tool in curl tar sha256sum; do command -v "$tool" >/dev/null; done
mkdir -p "$WORK_DIR/downloads" "$WORK_DIR/bin" "$WORK_DIR/builds"
build=$(mktemp -d "$WORK_DIR/builds/build-XXXXXXXX")
export GOENV=off GOTOOLCHAIN=local CGO_ENABLED=0 GOFIPS140=off GOOS=linux GOARCH=amd64
unset GOEXPERIMENT GODEBUG GOFLAGS
export GOMAXPROCS=${GOMAXPROCS:-2}
export GOCACHE="$WORK_DIR/go-cache" GOMODCACHE="$WORK_DIR/go-mod-cache" GOPATH="$WORK_DIR/go-path"

download() {
  local url=$1 destination=$2 checksum=$3
  if ! test -f "$destination"; then
    curl --fail --location --retry 2 --connect-timeout 15 --max-time 300 "$url" -o "$destination.partial"
    printf '%s  %s\n' "$checksum" "$destination.partial" | sha256sum -c -
    mv "$destination.partial" "$destination"
  fi
  printf '%s  %s\n' "$checksum" "$destination" | sha256sum -c -
}

download "https://go.dev/dl/$BOOTSTRAP_VERSION.linux-amd64.tar.gz" \
  "$WORK_DIR/downloads/bootstrap.tar.gz" "$BOOTSTRAP_SHA256"
download "https://codeload.github.com/golang/go/tar.gz/$GO_COMMIT" \
  "$WORK_DIR/downloads/go-source.tar.gz" "$GO_SOURCE_SHA256"
download "https://codeload.github.com/cloudflare/cloudflared/tar.gz/$CLOUDFLARED_COMMIT" \
  "$WORK_DIR/downloads/cloudflared-source.tar.gz" "$CLOUDFLARED_SOURCE_SHA256"
download "https://github.com/cloudflare/cloudflared/releases/download/$CLOUDFLARED_VERSION/cloudflared-linux-amd64" \
  "$WORK_DIR/bin/cloudflared-official" "$CLOUDFLARED_RELEASE_SHA256"
chmod 700 "$WORK_DIR/bin/cloudflared-official"
mkdir "$build/bootstrap" "$build/go" "$build/cloudflared"
tar -xzf "$WORK_DIR/downloads/bootstrap.tar.gz" -C "$build/bootstrap" --strip-components=1
tar -xzf "$WORK_DIR/downloads/go-source.tar.gz" -C "$build/go" --strip-components=1
tar -xzf "$WORK_DIR/downloads/cloudflared-source.tar.gz" -C "$build/cloudflared" --strip-components=1

# GitHub source archives have no .git metadata. This VERSION identifies the pin.
printf 'devel go1.28-%.12s\n' "$GO_COMMIT" >"$build/go/VERSION"
export GOROOT_BOOTSTRAP="$build/bootstrap"
(
  cd "$build/go/src"
  unset GOROOT GOFLAGS
  ./make.bash
) >"$build/go-build.log" 2>&1 || { tail -n 30 "$build/go-build.log"; exit 1; }
export GOROOT="$build/go"
go="$GOROOT/bin/go"
export GOFLAGS=-mod=readonly
version="$CLOUDFLARED_VERSION-pqc-test-go-master-${GO_COMMIT:0:12}"
timestamp=$(date -u +'%Y-%m-%dT%H:%M:%SZ')
(
  cd "$build/cloudflared"
  sha256sum go.mod go.sum >"$build/module-files-before.sha256"
  "$go" mod download
  "$go" build -trimpath -mod=readonly -buildvcs=false \
    -ldflags "-X main.Version=$version -X main.BuildTime=$timestamp -X github.com/cloudflare/cloudflared/cmd/cloudflared/updater.BuiltForPackageManager=local-pqc-test" \
    -o "$WORK_DIR/bin/cloudflared-fixed" ./cmd/cloudflared
  sha256sum -c "$build/module-files-before.sha256"
  "$go" test -mod=readonly ./tlsconfig -count=1
  # The full Linux crypto suite has a separate draft-Kyber expectation; see docs/test-results.md.
  "$go" test -mod=readonly ./crypto -run '^(TestCurvePreferences|TestCurvePreferenceUnknownMode|TestReturnedSliceIsIndependent)$' -count=1
)
(
  cd "$ROOT/repro/go-client"
  "$go" build -trimpath -mod=readonly -o "$WORK_DIR/bin/go-client" .
)
"$go" test crypto/tls -run '^(TestAdvertisedSignatureAlgorithms|TestSupportedSignatureAlgorithmsMLDSAGating|TestHandshakeMLDSA)$' -count=1
"$go" version -m "$WORK_DIR/bin/cloudflared-fixed" >"$build/build-info.txt"
sha256sum "$WORK_DIR/bin/cloudflared-fixed" >"$build/binary.sha256"
printf 'Built the test clients in %s/bin\n' "$WORK_DIR"
printf 'Run the fixed binary with GODEBUG=tlssigalgscert=0. Its unchanged module targets Go 1.27.4.\n'
printf 'Build details are local-only: %s\n' "$build"
