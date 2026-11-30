#!/bin/bash
# Independent Mac App Store target. No CLI, external updater, shell tools, or background agent.
set -euo pipefail
cd "$(dirname "$0")"
task_out="${ROOMY_STORE_OUTPUT:-../build/app-store/Roomy.app}"
task_identity="${ROOMY_STORE_SIGN_IDENTITY:--}"
mkdir -p "$task_out/Contents/MacOS" "$task_out/Contents/Resources" ../build/app-store/objects
cp Info.plist "$task_out/Contents/Info.plist"
cp PrivacyInfo.xcprivacy "$task_out/Contents/Resources/"
task_iconset="../build/app-store/AppIcon.iconset"
mkdir -p "$task_iconset"
for task_size in 16 32 128 256 512; do
  sips -z "$task_size" "$task_size" Resources/AppIcon.png --out "$task_iconset/icon_${task_size}x${task_size}.png" >/dev/null
  task_retina=$((task_size * 2))
  sips -z "$task_retina" "$task_retina" Resources/AppIcon.png --out "$task_iconset/icon_${task_size}x${task_size}@2x.png" >/dev/null
done
iconutil -c icns "$task_iconset" -o "$task_out/Contents/Resources/AppIcon.icns"
task_inputs="$(mktemp ../build/app-store/store-inputs.XXXXXX)"
trap 'rm -f "$task_inputs"' EXIT
python3 - "$task_inputs" <<'PY'
from pathlib import Path
import hashlib,json,sys
files=sorted(Path('Sources').glob('*.swift'))+[Path(p) for p in ['Info.plist','Store.entitlements','PrivacyInfo.xcprivacy','Resources/AppIcon.png']]
Path(sys.argv[1]).write_text(json.dumps({str(p):hashlib.sha256(p.read_bytes()).hexdigest() for p in files}))
PY
for task_arch in arm64 x86_64; do
  swiftc -O -whole-module-optimization -parse-as-library -target "$task_arch-apple-macos14.0" \
    -framework AppKit -framework SwiftUI Sources/*.swift -o "../build/app-store/objects/Roomy-$task_arch"
done
/usr/bin/lipo -create ../build/app-store/objects/Roomy-arm64 ../build/app-store/objects/Roomy-x86_64 -output "$task_out/Contents/MacOS/Roomy"
python3 - "$task_inputs" "$task_out/Contents/Resources/BuildInfo.json" <<'PY'
from pathlib import Path
import hashlib,json,sys
expected=json.loads(Path(sys.argv[1]).read_text())
assert all(hashlib.sha256(Path(name).read_bytes()).hexdigest()==digest for name,digest in expected.items()),'Source changed during build; rebuild the store target'
Path(sys.argv[2]).write_text(json.dumps({'sourceFiles':expected,'architectures':['arm64','x86_64']},indent=2)+'\n')
PY
mkdir -p "$task_out/Contents/Resources/Licenses"
cp ../../LICENSE ../../LICENSES/GPL-3.0-only.txt "$task_out/Contents/Resources/Licenses/"
codesign --force --options runtime --sign "$task_identity" --entitlements Store.entitlements "$task_out"
codesign --verify --deep --strict "$task_out"
echo "✓ $task_out (sandboxed arm64+x86_64; distribution signing is a separate step)"
