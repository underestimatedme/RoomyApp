#!/usr/bin/env python3
"""Sign and optionally notarize a GUI release without modifying the development build."""
import argparse, base64, hashlib, json, os, plistlib, re, shutil, subprocess, tempfile
from pathlib import Path
from urllib.parse import urlparse
import xml.etree.ElementTree as ET

ROOT=Path(__file__).resolve().parents[2]
def run(*args, **kwargs):
    return subprocess.check_output([str(x) for x in args], text=True, **kwargs).strip()
def public_key(path):
    text=Path(path).read_text().strip()
    if len(base64.b64decode(text,validate=True))!=32: raise ValueError('Public key must be 32 bytes')
    return text
def https(value):
    url=urlparse(value)
    if url.scheme!='https' or not url.hostname or url.username or url.password or url.fragment: raise ValueError('Expected HTTPS URL')
    return value

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--app',default=str(ROOT/'app/build/Roomy.app'));p.add_argument('--output',required=True)
    p.add_argument('--identity',required=True);p.add_argument('--license-key',required=True);p.add_argument('--update-key',required=True)
    p.add_argument('--feed-url',required=True);p.add_argument('--download-base',required=True)
    p.add_argument('--notary-profile');p.add_argument('--sparkle-account',default='roomy-updates')
    a=p.parse_args();dest=Path(a.output).absolute();source=Path(a.app).absolute()
    if dest.exists(): raise ValueError('Output already exists; choose a new release directory')
    if not a.identity.startswith('Developer ID Application:'): raise ValueError('Developer ID Application identity required')
    licensekey=public_key(a.license_key);updatekey=public_key(a.update_key);https(a.feed_url);https(a.download_base)
    account_key=run(ROOT/'app/build/vendor/Sparkle-2.10.0/bin/generate_keys','--account',a.sparkle_account,'-p')
    if account_key != updatekey: raise ValueError('Update public key does not match Sparkle signing account')
    info=plistlib.loads((source/'Contents/Info.plist').read_bytes())
    version=info['CFBundleShortVersionString'];build=info['CFBundleVersion']
    for binary in [source/'Contents/MacOS/Roomy', source/'Contents/Helpers/roomy', source/'Contents/Library/RoomyScheduler.app/Contents/MacOS/RoomyScheduler']:
        if set(run('/usr/bin/lipo','-archs',binary).split()) != {'arm64','x86_64'}:
            raise ValueError('GUI release requires universal arm64+x86_64 app and bundled CLI')

    if not re.fullmatch(r'[0-9]+(?:\.[0-9]+){2}',version): raise ValueError('Invalid version')
    dest.mkdir(parents=True);app=dest/'Roomy.app';run('/usr/bin/ditto',source,app)
    info.update(RoomyDistribution='release',RoomyLicensePublicKey=licensekey,SUFeedURL=a.feed_url,SUPublicEDKey=updatekey,
                SUEnableAutomaticChecks=False,SUAutomaticallyUpdate=False,SUEnableInstallerLauncherService=True,SUVerifyUpdateBeforeExtraction=True)
    (app/'Contents/Info.plist').write_bytes(plistlib.dumps(info))
    signing=['/usr/bin/codesign','--force','--timestamp','--options','runtime','--sign',a.identity]
    # Sign actual Mach-O files, then all nested code bundles from deepest to outermost.
    mach_headers={b'\xcf\xfa\xed\xfe',b'\xce\xfa\xed\xfe',b'\xca\xfe\xba\xbe',b'\xbe\xba\xfe\xca',b'\xfe\xed\xfa\xcf'}
    for path in sorted(app.rglob('*'),key=lambda x:len(x.parts),reverse=True):
        if path.is_symlink() or not path.is_file(): continue
        with path.open('rb') as f: header=f.read(4)
        if header in mach_headers: run(*signing,path)
    bundles=[x for x in app.rglob('*') if not x.is_symlink() and x.is_dir() and x.suffix in ('.xpc','.app','.framework')]
    for path in sorted(bundles,key=lambda x:len(x.parts),reverse=True): run(*signing,path)
    run(*signing,'--entitlements',ROOT/'app/app.entitlements',app)
    run('/usr/bin/codesign','--verify','--deep','--strict',app)
    manifest={'version':version,'build':build,'architectures':['arm64','x86_64'],'signing':a.identity,'notarized':False,'feedURL':a.feed_url}
    def notarize(path):
        response=json.loads(run('xcrun','notarytool','submit',path,'--keychain-profile',a.notary_profile,'--wait','--output-format','json'))
        (dest/(path.name+'.notary.json')).write_text(json.dumps(response,indent=2)+'\n')
        if response.get('status')!='Accepted': raise ValueError('Notarization not accepted: '+response.get('status','unknown'))
    if a.notary_profile:
        archive=dest/'Roomy-notarization.zip';run('/usr/bin/ditto','-c','-k','--keepParent',app,archive);notarize(archive)
        run('xcrun','stapler','staple',app);run('xcrun','stapler','validate',app)
        run('/usr/sbin/spctl','--assess','--type','execute','--verbose',app)
        archive.unlink()
    dmg=dest/f'Roomy-{version}.dmg'
    with tempfile.TemporaryDirectory(prefix='roomy-release-') as temporary:
        stage=Path(temporary);run('/usr/bin/ditto',app,stage/'Roomy.app');(stage/'Applications').symlink_to('/Applications')
        run('/usr/bin/hdiutil','create','-volname','Roomy','-srcfolder',stage,'-format','UDZO',dmg)
    run('/usr/bin/codesign','--force','--timestamp','--sign',a.identity,dmg)
    if a.notary_profile:
        notarize(dmg);run('xcrun','stapler','staple',dmg);run('xcrun','stapler','validate',dmg)
        run('/usr/sbin/spctl','--assess','--type','open','--context','context:primary-signature','--verbose',dmg)
        manifest['notarized']=True
    sign=run(ROOT/'app/build/vendor/Sparkle-2.10.0/bin/sign_update','--account',a.sparkle_account,dmg)
    signature=re.search(r'sparkle:edSignature="([^"]+)"',sign)
    if not signature: raise ValueError('Sparkle did not return update signature')
    namespace='http://www.andymatuschak.org/xml-namespaces/sparkle';ET.register_namespace('sparkle',namespace)
    root=ET.Element('rss',version='2.0');channel=ET.SubElement(root,'channel');ET.SubElement(channel,'title').text='Roomy Updates'
    item=ET.SubElement(channel,'item');ET.SubElement(item,'title').text='Roomy '+version
    ET.SubElement(item,'{'+namespace+'}version').text=build;ET.SubElement(item,'{'+namespace+'}shortVersionString').text=version
    ET.SubElement(item,'{'+namespace+'}minimumSystemVersion').text='14.0'
    ET.SubElement(item,'enclosure',{'url':a.download_base.rstrip('/')+'/'+dmg.name,'length':str(dmg.stat().st_size),'type':'application/octet-stream','{'+namespace+'}edSignature':signature.group(1)})
    ET.ElementTree(root).write(dest/'appcast.xml',encoding='utf-8',xml_declaration=True)
    manifest['sha256']=hashlib.sha256(dmg.read_bytes()).hexdigest();manifest['artifact']=dmg.name
    (dest/'release-manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(manifest,indent=2))
if __name__=='__main__': main()
