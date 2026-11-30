#!/usr/bin/env python3
"""Operator-only Developer ID CLI packaging from verified per-architecture build receipts."""
import argparse, hashlib, importlib.util, json, plistlib, re, subprocess, tempfile, zipfile
from pathlib import Path
ROOT=Path(__file__).resolve().parents[2]
spec=importlib.util.spec_from_file_location('core_package',ROOT/'app/tools/package-cli.py')
core=importlib.util.module_from_spec(spec);spec.loader.exec_module(core)
def run(*args):return subprocess.check_output([str(x) for x in args],text=True).strip()
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--output',required=True);p.add_argument('--identity',required=True);p.add_argument('--notary-profile',required=True);a=p.parse_args()
 if not a.identity.startswith('Developer ID Application:'):raise ValueError('Developer ID Application identity required')
 dest=Path(a.output).absolute()
 if dest.exists():raise ValueError('Output already exists')
 entries=[(name,core.read_file(name),0o755 if name.endswith('.sh') else 0o644) for name in core.source_files()]
 expected={name:hashlib.sha256(data).hexdigest() for name,data,_ in entries if name.startswith(('app/Sources/Scanner/','app/cli/')) and name.endswith('.swift')}
 inputs={}
 for arch in ['arm64','x86_64']:
  binary=ROOT/'app/build'/('roomy-'+arch);data=binary.read_bytes();receipt=json.loads((ROOT/'app/build'/('roomy-'+arch+'-build.json')).read_text())
  if receipt.get('sourceFiles')!=expected or receipt.get('binarySHA256')!=hashlib.sha256(data).hexdigest() or receipt.get('architecture')!=arch:raise ValueError('Stale CLI build: '+arch)
  if run('/usr/bin/lipo','-archs',binary)!=arch:raise ValueError('Architecture mismatch')
  inputs[arch]=data
 version=plistlib.loads((ROOT/'app/Info.plist').read_bytes())['CFBundleShortVersionString']
 if not re.fullmatch(r'\d+\.\d+\.\d+',version):raise ValueError('Invalid release version')
 dest.mkdir(parents=True)
 with tempfile.TemporaryDirectory(prefix='roomy-cli-release-') as folder:
  stage=Path(folder);signed={}
  for arch,data in inputs.items():
   binary=stage/arch/'roomy';binary.parent.mkdir();binary.write_bytes(data);binary.chmod(0o755)
   if run(binary,'version')!='roomy '+version:raise ValueError('GUI/CLI version mismatch')
   run('/usr/bin/codesign','--force','--timestamp','--options','runtime','--sign',a.identity,binary)
   run('/usr/bin/codesign','--verify','--strict',binary);signed[arch]=binary.read_bytes()
  submission=dest/'cli-notarization.zip'
  with zipfile.ZipFile(submission,'w',zipfile.ZIP_DEFLATED) as z:
   for arch in signed:z.write(stage/arch/'roomy',arch+'/roomy')
  result=json.loads(run('xcrun','notarytool','submit',submission,'--keychain-profile',a.notary_profile,'--wait','--output-format','json'))
  (dest/'notarization.json').write_text(json.dumps(result,indent=2)+'\n')
  if result.get('status')!='Accepted':raise ValueError('CLI notarization not accepted')
  source_name=f'roomy-{version}-source.tar.gz'
  core.archive(dest/source_name,f'roomy-{version}-source',entries+[('README.md',core.read_file('docs/core-readme.md'),0o644)])
  artifacts=[source_name]
  for arch,data in signed.items():
   name=f'roomy-{version}-macos-{arch}.tar.gz';prefix=f'roomy-{version}-macos-{arch}'
   notice=f'Roomy {version} — free CLI, macOS 14+, {arch}.\nDeveloper ID signed and Apple notarized.\nNo GUI purchase or activation required.\nInstall: bash install.sh [--prefix DIRECTORY] [--replace]\nCore/CLI: GPL-3.0-only; matching source: {source_name}\nmacOS may need network access for first-launch notarization validation.\n'
   values=[('roomy',data,0o755),('README.txt',notice.encode(),0o644),('install.sh',core.read_file('app/tools/install-cli.sh'),0o755)]
   values += [(name,core.read_file(name),0o644) for name in ['LICENSE','LICENSES/GPL-3.0-only.txt','docs/cli.md','docs/licensing.md']]
   core.archive(dest/name,prefix,values);artifacts.append(name)
  checks=[{'file':name,'sha256':hashlib.sha256((dest/name).read_bytes()).hexdigest()} for name in artifacts]
  manifest={'schemaVersion':1,'version':version,'architectures':['arm64','x86_64'],'minimumMacOS':'14.0','cliPrice':'free','sourceLicense':'GPL-3.0-only','signing':'Developer ID Application','notarized':True,'notarizationID':result.get('id'),'artifacts':checks}
  (dest/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n');(dest/'SHA256SUMS').write_text(''.join(x['sha256']+'  '+x['file']+'\n' for x in checks))
  submission.unlink()
  print(json.dumps(manifest,indent=2))
if __name__=='__main__':main()
