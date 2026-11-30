#!/usr/bin/env python3
"""Read-only bundle checks: never registers a background service."""
import plistlib
import sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
source=root/'scheduler/com.atlaspaces.roomy.scheduler.plist'
assert source.exists(), 'missing launch agent definition'
p=plistlib.loads(source.read_bytes())
assert p['StartInterval']==900 and p['RunAtLoad'] is True
assert p['ProgramArguments'][1:]==['--tick']
assert p['BundleProgram'].startswith('Contents/Library/')
assert not p.get('KeepAlive')
if len(sys.argv)>1:
 app=Path(sys.argv[1]); helper=app/p['BundleProgram']
 assert helper.is_file(), 'background binary missing from app'
 assert (app/'Contents/Library/LaunchAgents'/source.name).is_file()
 info=plistlib.loads((helper.parents[1]/'Info.plist').read_bytes())
 assert info['LSUIElement'] is True
 assert info['CFBundleIdentifier']=='com.atlaspaces.roomy.scheduler'
 print('Bundled scheduler present')
print('Automation package checks passed')
