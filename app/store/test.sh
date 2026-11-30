#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
task_test_out="app/build/app-store/tests"
mkdir -p "$task_test_out"
swiftc -Onone -parse-as-library app/store/Sources/StoreScanner.swift app/store/tests/StoreScannerTests.swift -o "$task_test_out/StoreScannerTests"
"$task_test_out/StoreScannerTests"
swiftc -Onone -parse-as-library app/store/Sources/StoreScanner.swift app/store/Sources/StoreTrash.swift app/store/tests/StoreTrashTests.swift -o "$task_test_out/StoreTrashTests"
python3 - "$task_test_out" <<'PY'
from pathlib import Path
import plistlib,subprocess,sys
output=Path(sys.argv[1]).resolve();app=output/'Store Trash Validation.app';(app/'Contents/MacOS').mkdir(parents=True,exist_ok=True)
subprocess.run(['/usr/bin/ditto',str(output/'StoreTrashTests'),str(app/'Contents/MacOS/StoreTrashTests')],check=True)
(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleIdentifier':'com.atlaspaces.roomy.store.trash-test','CFBundleName':'Roomy Trash Validation','CFBundleExecutable':'StoreTrashTests','CFBundlePackageType':'APPL','LSMinimumSystemVersion':'14.0'}))
subprocess.run(['codesign','--force','--sign','-','--entitlements','app/store/Store.entitlements',str(app)],check=True)
subprocess.run([str(app/'Contents/MacOS/StoreTrashTests')],check=True)
PY
python3 -m py_compile app/store/package.py
python3 app/store/package.py --check
