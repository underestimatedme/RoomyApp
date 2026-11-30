import importlib.util, plistlib, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch
spec=importlib.util.spec_from_file_location('release',Path(__file__).parents[1]/'tools/release-macos.py')
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
class ReleaseGuards(unittest.TestCase):
    def test_wrong_key_is_rejected_before_output(self):
        with tempfile.TemporaryDirectory() as root:
            d=Path(root);(d/'key').write_text('AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=')
            args=['release','--output',str(d/'output'),'--identity','Developer ID Application: Fixture','--license-key',str(d/'key'),'--update-key',str(d/'key'),'--feed-url','https://example.com/appcast.xml','--download-base','https://example.com/files']
            with patch.object(sys,'argv',args),patch.object(module,'run',return_value='not-matching'):
                with self.assertRaisesRegex(ValueError,'does not match'):module.main()
            self.assertFalse((d/'output').exists())
    def test_single_architecture_refused_before_output(self):
        with tempfile.TemporaryDirectory() as root:
            d=Path(root);key='AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';(d/'key').write_text(key)
            app=d/'Roomy.app';(app/'Contents').mkdir(parents=True);(app/'Contents/Info.plist').write_bytes(plistlib.dumps({'CFBundleShortVersionString':'0.1.0','CFBundleVersion':'1'}))
            args=['release','--app',str(app),'--output',str(d/'output'),'--identity','Developer ID Application: Fixture','--license-key',str(d/'key'),'--update-key',str(d/'key'),'--feed-url','https://example.com/appcast.xml','--download-base','https://example.com/files']
            with patch.object(sys,'argv',args),patch.object(module,'run',side_effect=[key,'arm64']):
                with self.assertRaisesRegex(ValueError,'requires universal'):module.main()
            self.assertFalse((d/'output').exists())
if __name__=='__main__':unittest.main()
