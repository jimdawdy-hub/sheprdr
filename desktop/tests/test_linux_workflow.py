"""Check the Arch job without installing packages or compiling the desktop."""
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import unittest

import yaml


ROOT = Path(__file__).resolve().parents[2]
PACKAGE = "desktop/build/sheprdr-*.pkg.tar.zst"
SOURCE = "desktop/build/sheprdr-*-source.tar.gz"


class LinuxWorkflowTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Keep the Actions key 'on' as a string even with YAML 1.1 parsers.
        cls.workflow = yaml.load((ROOT / ".github/workflows/linux.yml").read_text(), Loader=yaml.BaseLoader)
        cls.job = cls.workflow["jobs"]["build"]
        cls.steps = cls.job["steps"]

    def test_read_only_pr_and_master_builds(self):
        self.assertEqual(self.workflow["on"], {"pull_request": "", "push": {"branches": ["master"]}})
        self.assertEqual(self.workflow["permissions"], {"contents": "read"})
        self.assertNotIn("permissions", self.job)
        self.assertEqual(list(self.workflow["jobs"]), ["build"])
        actions = [step for step in self.steps if "uses" in step]
        self.assertEqual([step["uses"].split("@")[0] for step in actions],
                         ["actions/checkout", "actions/upload-artifact"])
        self.assertEqual(actions[0]["with"]["persist-credentials"], "false")

    def test_arch_dependencies_and_unprivileged_build(self):
        container = self.job["container"]
        self.assertRegex(container["image"], r"^archlinux:")
        # Without an init process, killed orphans stay as zombies and
        # roster_test cannot see that they are gone.
        self.assertIn("--init", container["options"].split())
        self.assertEqual(self.job["defaults"]["run"]["shell"], "bash")
        for step in self.steps:
            if "run" in step:
                subprocess.run(["bash", "-n"], input=step["run"], text=True, check=True)
        checkout = next(i for i, step in enumerate(self.steps) if step.get("uses", "").startswith("actions/checkout@"))
        setup = "\n".join(step["run"] for step in self.steps[:checkout]).replace("\\\n", "")
        self.assertIn("x86_64", setup)
        self.assertRegex(setup, r"useradd .*builder")
        required = {"base-devel", "python-yaml", "git", "cmake", "ninja", "go",
                    "desktop-file-utils", "wayland-protocols", "libx11", "libxfixes"}
        # Read literal dependency lists without sourcing the package recipe.
        recipe = (ROOT / "desktop/arch/PKGBUILD").read_text()
        groups = re.findall(r"^(?:make|check)?depends=\(([^)]*)\)", recipe, re.M)
        self.assertTrue(groups, "Expected dependency lists in PKGBUILD")
        for group in groups:
            required.update(re.split(r"[<>=]", item)[0] for item in shlex.split(group, comments=True))
        pacman = next(line for line in setup.splitlines() if line.startswith("pacman "))
        installed = set(shlex.split(pacman, comments=True))
        self.assertIn("openssl-3", installed, "Both bridges require OpenSSL 3")
        for abi in ("libcrypto.so=3-64", "libssl.so=3-64"):
            self.assertIn(abi, recipe)
            required.discard(abi.split("=")[0])
        self.assertFalse(required - installed, f"Missing Arch packages: {sorted(required - installed)}")
        build = self.steps[checkout + 1]["run"]
        owner, command = build.split("\n", 1)
        self.assertRegex(owner, r'chown .*builder:builder "\$GITHUB_WORKSPACE"')
        args = shlex.split(command.replace("\\\n", ""))
        self.assertEqual(args[:6], ["runuser", "-u", "builder", "--", "env", "-i"])
        self.assertIn("HOME=/home/builder", args)
        self.assertEqual(args[-2], "-euc")
        self.assertIn("make test-native-media", args[-1])
        self.assertEqual(args[-1].strip().splitlines()[-1].strip(), "desktop/arch/build.sh")
        subprocess.run(["bash", "-n"], input=args[-1], text=True, check=True)

    def test_both_archives_required_before_one_upload(self):
        check, upload = self.steps[-2:]
        self.assertTrue(upload["uses"].startswith("actions/upload-artifact@"))
        self.assertEqual(upload["with"]["path"].splitlines(), [PACKAGE, SOURCE])
        self.assertEqual(upload["with"]["if-no-files-found"], "error")
        with tempfile.TemporaryDirectory() as tmp:
            package, source = [Path(tmp, pattern.replace("*", "1.0-1")) for pattern in (PACKAGE, SOURCE)]
            package.parent.mkdir(parents=True)
            for binary, archive in [(b"pkg", b"src"), (None, b"src"), (b"pkg", None),
                                    (None, None), (b"", b"src"), (b"pkg", b"")]:
                with self.subTest(binary=binary, archive=archive):
                    for path, content in ((package, binary), (source, archive)):
                        if content is not None:
                            path.write_bytes(content)
                        else:
                            path.unlink(missing_ok=True)
                    result = subprocess.run(["/bin/bash", "-eo", "pipefail", "-c", check["run"]], cwd=tmp,
                                            env={"PATH": tmp}, capture_output=True)
                    self.assertEqual(result.returncode == 0, bool(binary and archive), result.stderr)


if __name__ == "__main__":
    unittest.main()
