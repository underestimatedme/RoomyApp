#!/bin/bash
# Isolated UI preview: production shell and UI, demo data, no scan/cleanup handlers.
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_ARCH="${ROOMY_TEST_ARCH:-$(uname -m)}"
case "$TEST_ARCH" in arm64|x86_64) ;; *) echo "Unsupported test architecture: $TEST_ARCH" >&2; exit 2 ;; esac
out="build/tests/RoomyPreview.app/Contents"
mkdir -p "$out/MacOS" "$out/Resources/web" build/tests/window-sources
python3 - <<'PY'
from pathlib import Path
import plistlib
source = Path('Sources/main.swift').read_text()
definitions, separator, _ = source.partition('\nlet app = NSApplication.shared\n')
if not separator: raise SystemExit('Cannot locate app entry point')
# Only the test host disables the bridge; production licensing stays intact.
definitions = definitions.replace('registerHandlers(bridge)', '''registerHandlers(bridge)
        cfg.userContentController.addUserScript(WKUserScript(source: "window.native = undefined;", injectionTime: .atDocumentStart, forMainFrameOnly: true))''')
Path('build/tests/window-sources/main.swift').write_text(definitions + '\nfunc registerHandlers(_ bridge: Bridge) {}\n' + Path('tests/WindowShellTests.swift').read_text())
info = {'CFBundleExecutable': 'RoomyPreview', 'CFBundleIdentifier': 'com.atlaspaces.roomy.ui-preview', 'CFBundleName': 'Roomy Preview', 'CFBundlePackageType': 'APPL', 'NSHighResolutionCapable': True}
with open('build/tests/RoomyPreview.app/Contents/Info.plist', 'wb') as f: plistlib.dump(info, f)
PY
cp web/*.html web/*.svg web/*.js web/*.css web/*.png "$out/Resources/web/"
swiftc -Onone -target "$TEST_ARCH-apple-macos14.0" \
  -framework AppKit -framework WebKit -framework CryptoKit -framework Security -framework LocalAuthentication \
  build/tests/window-sources/main.swift Sources/SecurityPolicy.swift Sources/Scanner/RoomyLocalization.swift Sources/Scanner/OpenFileLimit.swift Sources/GUILicense.swift -o "$out/MacOS/RoomyPreview"
codesign --force --sign - build/tests/RoomyPreview.app
