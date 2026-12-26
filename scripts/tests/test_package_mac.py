"""Integration checks on the actual staged app, including helper launch without a stream."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import unittest

bundle = Path(__file__).resolve().parents[2] / "app" / ".build" / "Sheprdr.app"


class ReleaseBundleTests(unittest.TestCase):
    def test_application_license_is_included(self):
        source = Path(__file__).resolve().parents[2] / "LICENSE"
        notice = bundle / "Contents/Resources/Licenses/Sheprdr.txt"
        self.assertTrue(notice.is_file(), notice)
        self.assertEqual(notice.read_bytes(), source.read_bytes())

    def test_nla_needs_no_external_openssl_module(self):
        # A clean Mac has no Homebrew OpenSSL provider for Windows logins.
        winpr = (bundle / "Contents/Frameworks/libwinpr3.3.dylib").read_bytes()
        for setting in (b"WITH_INTERNAL_MD4=ON", b"WITH_INTERNAL_RC4=ON"):
            self.assertTrue(setting in winpr, f"Missing {setting!r}. Rerun make native-deps.")

    def test_version_matches_changelog(self):
        changelog = Path(__file__).resolve().parents[2] / "CHANGELOG.md"
        release = re.search(r"^## \[v\.(\d+\.\d+\.\d+)\]", changelog.read_text(), re.MULTILINE)
        self.assertIsNotNone(release)
        info = plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())
        self.assertEqual(info["CFBundleShortVersionString"], release.group(1))


class MoonlightBundleTests(unittest.TestCase):
    def test_isolated_helper(self):
        contents = bundle / "Contents"
        helper = contents / "Helpers" / "sheprdr-moonlight-helper"
        self.assertTrue(helper.is_file(), helper)
        subprocess.run(["codesign", "--verify", "--strict", helper], check=True)
        linked = subprocess.check_output(["otool", "-L", helper], text=True)
        for line in linked.splitlines()[1:]:
            self.assertTrue(line.strip().startswith(("/System/Library/", "/usr/lib/", "@rpath/")), line)
        # Without an inherited socket the real helper rejects the launch. This
        # also catches missing runtime dependencies or a dyld startup failure.
        launch = subprocess.run([helper], capture_output=True, close_fds=True, timeout=5)
        self.assertEqual(launch.returncode, 1, launch.stderr)
        self.assertEqual(launch.stdout + launch.stderr, b"")
        symbols = subprocess.check_output(["nm", contents / "MacOS" / "Sheprdr"], text=True)
        self.assertNotIn("_LiStartConnection", symbols)

    def test_helper_links_opus_statically_and_ships_its_license(self):
        contents = bundle / "Contents"
        helper = contents / "Helpers" / "sheprdr-moonlight-helper"
        notice = contents / "Resources" / "Licenses" / "opus.txt"
        self.assertTrue(notice.is_file(), notice)
        self.assertIn("Xiph.Org", notice.read_text())
        self.assertIn("_opus_decoder_create", subprocess.check_output(["nm", helper], text=True))
        self.assertNotIn("libopus", subprocess.check_output(["otool", "-L", helper], text=True))


if __name__ == "__main__":
    bundle = Path(sys.argv.pop(1))
    unittest.main()
