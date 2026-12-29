"""Integration checks on the actual staged app, including helper launch without a stream."""
import os
from pathlib import Path
import platform
import plistlib
import re
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

root = Path(__file__).resolve().parents[2]
bundle = root / "app" / ".build" / "Sheprdr.app"
product = root / "app" / ".build" / "release" / "SheprdrCompanion"
sdk = root / "vendor" / "xcframeworks"


class ReleaseBundleTests(unittest.TestCase):
    def test_media_permission_descriptions(self):
        info = plistlib.loads((root / "app/Info.plist").read_bytes())
        self.assertIn("microphone", info.get("NSMicrophoneUsageDescription", "").lower())
        camera = info.get("NSCameraUsageDescription", "").lower()
        self.assertIn("camera", camera)
        self.assertIn("preview", camera)
        self.assertIn("remote desktop", camera)

    def test_packaged_media_descriptions_match(self):
        source = plistlib.loads((root / "app/Info.plist").read_bytes())
        packaged = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        for key in ("NSMicrophoneUsageDescription", "NSCameraUsageDescription"):
            self.assertEqual(packaged[key], source[key])

    def test_packaged_media_headers(self):
        headers = sdk / f"Sheprdr-rdp.xcframework/macos-{platform.machine()}/Headers"
        self.assertTrue((headers / "sheprdr_media.h").is_file())

    def test_swift_product_linked_after_the_native_archives(self):
        # Re-signing the bundle updates its timestamp even when SwiftPM reused a stale executable.
        for name in ("rdp", "moonlight"):
            archive = sdk / f"Sheprdr-{name}.xcframework/macos-{platform.machine()}/libsheprdr_{name}_xc.a"
            self.assertGreaterEqual(product.stat().st_mtime_ns, archive.stat().st_mtime_ns,
                                    f"SwiftPM did not relink {product.name} with {archive.name}")

    def test_application_license_is_included(self):
        source = Path(__file__).resolve().parents[2] / "LICENSE"
        notice = bundle / "Contents/Resources/Licenses/Sheprdr.txt"
        self.assertTrue(notice.is_file(), notice)
        self.assertEqual(notice.read_bytes(), source.read_bytes())

    def test_icon_named_in_info_plist_is_included(self):
        info = plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())
        icon = bundle / "Contents/Resources" / f'{info["CFBundleIconFile"]}.icns'
        self.assertEqual(icon.read_bytes(), (root / "assets/icon/Sheprdr.icns").read_bytes())

    def test_nla_needs_no_external_openssl_module(self):
        # A clean Mac has no Homebrew OpenSSL provider for Windows logins.
        winpr = (bundle / "Contents/Frameworks/libwinpr3.3.dylib").read_bytes()
        for setting in (b"WITH_INTERNAL_MD4=ON", b"WITH_INTERNAL_RC4=ON"):
            self.assertTrue(setting in winpr, f"Missing {setting!r}. Rerun make native-deps.")

    def test_every_bundled_file_runs_on_the_oldest_supported_macos(self):
        def version(text):
            return tuple(map(int, text.split(".")))[:2]

        contents = bundle / "Contents"
        oldest = plistlib.loads((contents / "Info.plist").read_bytes())["LSMinimumSystemVersion"]
        for path in [file for name in ("MacOS", "Helpers", "Frameworks") for file in (contents / name).iterdir()]:
            with self.subTest(path.name):
                needs = re.search(r"minos (\S+)", subprocess.check_output(["otool", "-l", path], text=True)).group(1)
                self.assertLessEqual(version(needs), version(oldest))

    def test_base_version_matches_changelog(self):
        changelog = Path(__file__).resolve().parents[2] / "CHANGELOG.md"
        release = re.search(r"^## \[v\.(\d+\.\d+\.\d+)\]", changelog.read_text(), re.MULTILINE)
        self.assertIsNotNone(release)
        info = plistlib.loads((root / "app/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleShortVersionString"], release.group(1))

    def test_about_version_identifies_the_build(self):
        source = plistlib.loads((root / "app/Info.plist").read_bytes())
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        series, base_patch = source["CFBundleShortVersionString"].rsplit(".", 1)
        actual_series, actual_patch = info["CFBundleShortVersionString"].rsplit(".", 1)
        self.assertEqual(actual_series, series)
        self.assertGreater(int(actual_patch), int(base_patch))
        build = int(info["CFBundleVersion"])
        if "SHEPRDR_MAC_RUN_BASE" in os.environ:
            self.assertEqual(build, int(os.environ["GITHUB_RUN_NUMBER"]))
            self.assertEqual(int(actual_patch) - int(base_patch), build - int(os.environ["SHEPRDR_MAC_RUN_BASE"]))
        else:
            self.assertGreater(build, int(source["CFBundleVersion"]))

    def test_local_rebuild_increments_about_version(self):
        app_info = runpy.run_path(str(root / "scripts/package-mac.py"))["app_info"]
        with tempfile.TemporaryDirectory() as tmp, patch.dict(os.environ, clear=True):
            dest = Path(tmp) / "Sheprdr.app"
            (dest / "Contents").mkdir(parents=True)
            first = app_info(dest)
            (dest / "Contents/Info.plist").write_bytes(plistlib.dumps(first))
            second = app_info(dest)
            series, number = first["CFBundleShortVersionString"].rsplit(".", 1)
            self.assertEqual(second["CFBundleShortVersionString"], f"{series}.{int(number) + 1}")
            self.assertEqual(int(second["CFBundleVersion"]), int(first["CFBundleVersion"]) + 1)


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
    if sys.argv[1:2] == ["--linked"]:
        product, sdk = map(Path, sys.argv[2:4])
        del sys.argv[1:4]
    unittest.main()
