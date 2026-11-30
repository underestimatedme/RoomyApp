#!/bin/bash
# Only synthetic scan data and the production native save panel; no cleanup handlers.
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_ARCH="${ROOMY_TEST_ARCH:-$(uname -m)}"
case "$TEST_ARCH" in arm64|x86_64) ;; *) echo "Unsupported test architecture: $TEST_ARCH" >&2; exit 2 ;; esac
out="build/tests/RoomyReviewPreview.app/Contents"
mkdir -p "$out/MacOS" "$out/Resources/web" build/tests/review-sources
python3 - <<'PY'
from pathlib import Path
import plistlib
source = Path('Sources/main.swift').read_text().partition('\nlet app = NSApplication.shared\n')[0]
Path('build/tests/review-sources/main.swift').write_text(source+'\n'+Path('gui-tests/ReviewExportPreview.swift').read_text())
info={'CFBundleExecutable':'RoomyReviewPreview','CFBundleIdentifier':'com.atlaspaces.roomy.review-preview','CFBundleName':'Roomy Review Preview','CFBundlePackageType':'APPL','NSHighResolutionCapable':True}
Path('build/tests/RoomyReviewPreview.app/Contents/Info.plist').write_bytes(plistlib.dumps(info))
PY
node -e 'process.stdout.write(JSON.stringify(require("./web/cleanup-core.js").demoPayload()))' > "$out/Resources/fixture.json"
cp web/*.html web/*.svg web/*.js web/*.css web/*.png "$out/Resources/web/"
swiftc -Onone -target "$TEST_ARCH-apple-macos14.0" \
  -framework AppKit -framework WebKit -framework CryptoKit -framework Security -framework LocalAuthentication \
  build/tests/review-sources/main.swift Sources/SecurityPolicy.swift Sources/Scanner/RoomyLocalization.swift Sources/Scanner/OpenFileLimit.swift Sources/GUILicense.swift Sources/CleanupReviewExport.swift -o "$out/MacOS/RoomyReviewPreview"
codesign --force --sign - build/tests/RoomyReviewPreview.app
