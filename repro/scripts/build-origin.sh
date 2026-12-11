#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
require_linux
mkdir -p "$WORK_DIR/publish" "$WORK_DIR/build"
docker run --rm --network none --cpus=2 --memory=1g \
  --user "$(id -u):$(id -g)" -e HOME=/tmp -e DOTNET_CLI_HOME=/tmp -e DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 \
  -e DOTNET_CLI_TELEMETRY_OPTOUT=1 -v "$ROOT/repro/kestrel:/src:ro" -v "$WORK_DIR:/work" \
  --entrypoint dotnet "$DOTNET_IMAGE" publish /src/Origin.csproj -c Release \
  -o /work/publish -p:UseAppHost=false -p:BaseOutputPath=/work/build/bin/ -p:BaseIntermediateOutputPath=/work/build/obj/ \
  -p:MSBuildProjectExtensionsPath=/work/build/obj/ --configfile /src/NuGet.Config
