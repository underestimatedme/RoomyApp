#!/usr/bin/env python3
"""Validate and sign the independent sandbox target for Mac App Store delivery."""
import argparse
import datetime
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent

def call(*args):
    return subprocess.check_output([str(a) for a in args], text=True, stderr=subprocess.STDOUT).strip()

def inspect(app):
    info = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    ent = plistlib.loads(subprocess.check_output(['codesign', '-d', '--entitlements', ':-', str(app)], stderr=subprocess.DEVNULL))
    assert info['CFBundleIdentifier'] == 'com.atlaspaces.roomy.store', 'Wrong app target'
    assert ent.get('com.apple.security.app-sandbox') is True, 'Sandbox is required'
    assert ent.get('com.apple.security.files.user-selected.read-write') is True, 'User-selected access is required'
    assert not any('temporary-exception' in k or 'allow-jit' in k or 'network.' in k for k in ent), 'Unexpected entitlement'
    assert not any(k.startswith('SU') for k in info), 'External updater must be absent'
    assert not any((app / ('Contents/' + name)).exists() for name in ['Helpers', 'Frameworks', 'Library/LaunchAgents']), 'Unexpected helper/updater'
    assert set(call('lipo', '-archs', app / 'Contents/MacOS/Roomy').split()) == {'arm64', 'x86_64'}, 'Universal binary required'
    manifest = plistlib.loads((app / 'Contents/Resources/PrivacyInfo.xcprivacy').read_bytes())
    assert manifest['NSPrivacyTracking'] is False and manifest['NSPrivacyCollectedDataTypes'] == []
    receipt = json.loads((app / 'Contents/Resources/BuildInfo.json').read_text())
    expected = sorted(ROOT.joinpath('Sources').glob('*.swift')) + [ROOT / name for name in ['Info.plist', 'Store.entitlements', 'PrivacyInfo.xcprivacy', 'Resources/AppIcon.png']]
    current = {str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest() for path in expected}
    assert receipt['sourceFiles'] == current, 'Source changed since build; rebuild the store target'
    call('codesign', '--verify', '--deep', '--strict', app)
    return info, ent

def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app', type=Path, default=ROOT.parent / 'build/app-store/Roomy.app')
    p.add_argument('--check', action='store_true', help='Validate the local candidate without distribution signing')
    p.add_argument('--profile', type=Path)
    p.add_argument('--identity', help='Apple Distribution or Mac App Distribution identity')
    p.add_argument('--installer-identity', help='Mac Installer Distribution identity')
    p.add_argument('--output', type=Path)
    a = p.parse_args()
    info, ent = inspect(a.app)
    if a.check:
        print(json.dumps({'bundleId': info['CFBundleIdentifier'], 'version': info['CFBundleShortVersionString'],
                         'build': info['CFBundleVersion'], 'sandboxed': True, 'architectures': ['arm64','x86_64'],
                         'localCandidateVerified': True, 'distributionReady': False}, indent=2))
        return
    if not all([a.profile, a.identity, a.installer_identity, a.output]):
        p.error('Distribution requires --profile, --identity, --installer-identity, and --output')
    if a.output.exists():
        p.error('Output exists; existing releases are preserved')
    if not a.identity.startswith(('Apple Distribution:', '3rd Party Mac Developer Application:')):
        p.error('App Store application distribution identity required')
    if not a.installer_identity.startswith(('Mac Installer Distribution:', '3rd Party Mac Developer Installer:')):
        p.error('Mac App Store installer distribution identity required')
    profile = plistlib.loads(subprocess.check_output(['security', 'cms', '-D', '-i', str(a.profile)], stderr=subprocess.DEVNULL))
    expires = profile['ExpirationDate']
    assert expires > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None), 'Expired provisioning profile'
    assert 'OSX' in profile.get('Platform', []), 'A macOS provisioning profile is required'
    assert not profile.get('ProvisionedDevices') and not profile.get('ProvisionsAllDevices'), 'App Store profile required'
    allowed = profile['Entitlements']
    app_id = allowed.get('com.apple.application-identifier', allowed.get('application-identifier', ''))
    team = profile['TeamIdentifier'][0]
    assert app_id == team + '.' + info['CFBundleIdentifier'], 'Provisioning profile belongs to another app'
    assert not allowed.get('get-task-allow') and not allowed.get('com.apple.security.get-task-allow'), 'Development profile is not distributable'
    ent['com.apple.application-identifier'] = app_id
    ent['com.apple.developer.team-identifier'] = team
    a.output.mkdir(parents=True)
    staged = a.output / 'Roomy.app'
    call('/usr/bin/ditto', a.app, staged)
    (staged / 'Contents/embedded.provisionprofile').write_bytes(a.profile.read_bytes())
    with tempfile.TemporaryDirectory(prefix='roomy-store-signing-') as temporary:
        signing = Path(temporary) / 'entitlements.plist'; signing.write_bytes(plistlib.dumps(ent))
        call('codesign', '--force', '--options', 'runtime', '--sign', a.identity, '--entitlements', signing, staged)
        prefix = Path(temporary) / 'certificate'
        call('codesign', '-d', '--extract-certificates=' + str(prefix), staged)
        assert Path(str(prefix) + '0').read_bytes() in profile['DeveloperCertificates'], 'Signing certificate does not match the profile'
    call('codesign', '--verify', '--deep', '--strict', staged)
    package = a.output / ('Roomy-' + info['CFBundleShortVersionString'] + '-MacAppStore.pkg')
    call('productbuild', '--component', staged, '/Applications', '--sign', a.installer_identity, package)
    call('pkgutil', '--check-signature', package)
    result = {'bundleId': info['CFBundleIdentifier'], 'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
              'profileUUID': profile['UUID'], 'package': package.name, 'sha256': hashlib.sha256(package.read_bytes()).hexdigest(),
              'signed': True, 'uploaded': False, 'submittedForReview': False}
    (a.output / 'manifest.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result, indent=2))

if __name__ == '__main__':
    main()
