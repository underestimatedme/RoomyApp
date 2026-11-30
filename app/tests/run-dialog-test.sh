#!/bin/bash
# Build an isolated native dialog test; run the printed executable.
# The harness presses Continue, Cancel, OK in its own sheets. No cleanup handlers are linked.
set -euo pipefail
cd "$(dirname "$0")/.."
TEST_ARCH="${ROOMY_TEST_ARCH:-$(uname -m)}"
case "$TEST_ARCH" in arm64|x86_64) ;; *) echo "Unsupported test architecture: $TEST_ARCH" >&2; exit 2 ;; esac
out="build/tests/RoomyDialogTests.app/Contents"
mkdir -p "$out/MacOS" "$out/Resources/web" build/tests/dialog-sources
python3 - <<'PY'
from pathlib import Path
import plistlib
source = Path('Sources/main.swift').read_text()
definitions, separator, _ = source.partition('\nlet app = NSApplication.shared\n')
if not separator:
    raise SystemExit('Cannot locate application entry point')
Path('build/tests/dialog-sources/main.swift').write_text(definitions + '\nfunc registerHandlers(_ bridge: Bridge) {}\n' + Path('tests/DialogTests.swift').read_text())
info = {'CFBundleExecutable': 'RoomyDialogTests', 'CFBundleIdentifier': 'com.atlaspaces.roomy.dialog-tests',
        'CFBundleName': 'RoomyDialogTests', 'CFBundlePackageType': 'APPL', 'NSHighResolutionCapable': True}
with open('build/tests/RoomyDialogTests.app/Contents/Info.plist', 'wb') as output:
    plistlib.dump(info, output)
Path('build/tests/RoomyDialogTests.app/Contents/Resources/web/index.html').write_text(
    '<!doctype html><title>Roomy 隔离弹窗测试</title><h1>确认、取消、错误提示测试</h1><p>只运行测试计数，不扫描或删除文件。</p>')
PY
swiftc -Onone -target "$TEST_ARCH-apple-macos14.0" \
  -framework AppKit -framework WebKit -framework CryptoKit -framework Security -framework LocalAuthentication \
  build/tests/dialog-sources/main.swift Sources/SecurityPolicy.swift Sources/Scanner/RoomyLocalization.swift Sources/Scanner/OpenFileLimit.swift Sources/GUILicense.swift -o "$out/MacOS/RoomyDialogTests"
codesign --force --sign - "build/tests/RoomyDialogTests.app"
echo "$PWD/$out/MacOS/RoomyDialogTests"
