"""Check the real packaged consumers, including case-insensitive filesystem safety."""
import os
from pathlib import Path
import plistlib
import subprocess
import unittest

BUNDLE = Path(__file__).parents[1] / "build/Roomy.app"


class CLIPackageTests(unittest.TestCase):
    def test_gui_entry_and_cli_are_distinct(self):
        with (BUNDLE / "Contents/Info.plist").open("rb") as handle:
            info = plistlib.load(handle)
        main = BUNDLE / "Contents/MacOS" / info["CFBundleExecutable"]
        helper = BUNDLE / "Contents/Helpers/roomy"
        self.assertTrue(helper.is_file(), "CLI must use an independent helper directory")
        self.assertTrue(main.is_file())
        self.assertFalse(os.path.samefile(main, helper), "CLI must not overwrite GUI on case-insensitive volumes")
        libraries = subprocess.check_output(["/usr/bin/otool", "-L", str(main)], text=True)
        self.assertIn("/WebKit.framework/", libraries, "application entry must remain the native webview executable")
        result = subprocess.run([str(helper), "--help"], capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Usage: roomy", result.stdout)


if __name__ == "__main__":
    unittest.main()
