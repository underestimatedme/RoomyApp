#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
task_stage=$(mktemp -d build/universal-stage.XXXXXX)
trap 'rm -rf "$task_stage"' EXIT
ROOMY_BUILD_ARCH=arm64 bash build.sh
/usr/bin/ditto build/Roomy.app "$task_stage/arm64.app"
# The standalone CLI package still uses this checkout's source and receipt.
ROOMY_BUILD_ARCH=arm64 bash tools/build-cli.sh
cp build/roomy "$task_stage/roomy-arm64"
cp build/roomy-build.json "$task_stage/roomy-arm64-build.json"
ROOMY_BUILD_ARCH=x86_64 bash build.sh
/usr/bin/ditto build/Roomy.app "$task_stage/x86_64.app"
# The standalone CLI package still uses this checkout's source and receipt.
ROOMY_BUILD_ARCH=x86_64 bash tools/build-cli.sh
cp build/roomy "$task_stage/roomy-x86_64"
cp build/roomy-build.json "$task_stage/roomy-x86_64-build.json"
/usr/bin/ditto "$task_stage/arm64.app" "$task_stage/Roomy-universal.app"
public_resources=Contents/Resources/PublicCLI
cmp "$task_stage/arm64.app/$public_resources/source.tar.gz" "$task_stage/x86_64.app/$public_resources/source.tar.gz"
cp "$task_stage/x86_64.app/$public_resources/build-x86_64.json" "$task_stage/Roomy-universal.app/$public_resources/"
for relative in Contents/MacOS/Roomy Contents/Helpers/roomy Contents/Library/RoomyScheduler.app/Contents/MacOS/RoomyScheduler; do
  lipo -create "$task_stage/arm64.app/$relative" "$task_stage/x86_64.app/$relative" -output "$task_stage/Roomy-universal.app/$relative"
done
codesign --force --sign - "$task_stage/Roomy-universal.app/Contents/Helpers/roomy"
codesign --force --sign - "$task_stage/Roomy-universal.app/Contents/Library/RoomyScheduler.app"
codesign --force --sign - --entitlements app.entitlements "$task_stage/Roomy-universal.app"
codesign --verify --deep --strict "$task_stage/Roomy-universal.app"
if [ -e build/Roomy-universal.app ]; then echo 'build/Roomy-universal.app already exists; preserve or remove old generated build first' >&2; exit 1; fi
mv "$task_stage/Roomy-universal.app" build/Roomy-universal.app
for arch in arm64 x86_64; do
  cp "$task_stage/roomy-$arch" "build/roomy-$arch"
  cp "$task_stage/roomy-$arch-build.json" "build/roomy-$arch-build.json"
done
# Restore the host-architecture development build and its matching receipt.
task_host=$(uname -m)
/usr/bin/ditto "$task_stage/$task_host.app" build/Roomy.app
cp "build/roomy-$task_host" build/roomy
cp "build/roomy-$task_host-build.json" build/roomy-build.json
lipo -archs build/Roomy-universal.app/Contents/MacOS/Roomy
