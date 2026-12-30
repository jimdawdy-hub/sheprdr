#!/usr/bin/env python3
"""Assemble SDK artifacts and an ad-hoc signed app bundle for this Mac's architecture."""

import argparse
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parent.parent
ARCH = platform.machine()
SLICE = f"macos-{ARCH}"


def run(*args):
    subprocess.run(args, check=True)


def output(*args):
    return subprocess.check_output(args, text=True).strip()


def xcframeworks(prefix, destination):
    for name, archives, headers, requirements in [
        (
            "rdp",
            ("sheprdr_rdp", "sheprdr_frame", "sheprdr_media"),
            ("sheprdr_rdp.h", "sheprdr_frame.h", "sheprdr_media.h"),
            "freerdp-client3, freerdp3, winpr3, libcrypto >= 3",
        ),
        (
            "moonlight",
            ("sheprdr_moonlight",),
            ("sheprdr_moonlight.h", "sheprdr_sunshine.h"),
            "libcrypto >= 3",
        ),
    ]:
        archive_name = f"libsheprdr_{name}_xc.a"
        bundle = destination / f"Sheprdr-{name}.xcframework"
        slice_path = bundle / SLICE
        include = slice_path / "Headers"
        include.mkdir(parents=True, exist_ok=True)
        run(
            "libtool", "-static", "-arch_only", ARCH, "-o", slice_path / archive_name,
            *(prefix / "lib" / f"lib{archive}.a" for archive in archives),
        )
        assert_arch(slice_path / archive_name)
        for header in headers:
            shutil.copy2(prefix / "include" / header, include)
        with (bundle / "Info.plist").open("wb") as out:
            plistlib.dump({
                "AvailableLibraries": [{
                    "HeadersPath": "Headers",
                    "LibraryIdentifier": SLICE,
                    "LibraryPath": archive_name,
                    "SupportedArchitectures": [ARCH],
                    "SupportedPlatform": "macos",
                }],
                "CFBundlePackageType": "XFWK",
                "XCFrameworkFormatVersion": "1.0",
            }, out)
        # Consume the slice from SwiftPM's existing system-library targets.
        pkgconfig = destination / "pkgconfig"
        pkgconfig.mkdir(exist_ok=True)
        (pkgconfig / f"sheprdr-{name}.pc").write_text(
            f'slice=${{pcfiledir}}/../{bundle.name}/{SLICE}\n\n'
            f"Name: sheprdr-{name}\nDescription: Sheprdr XCFramework slice\nVersion: 0.1.0\n"
            f"Requires: {requirements}\n"
            f'Libs: -L"${{slice}}" -lsheprdr_{name}_xc\nCflags: -I"${{slice}}/Headers"\n',
            encoding="utf-8",
        )


def assert_arch(path):
    if output("lipo", "-archs", path) != ARCH:
        raise RuntimeError(f"Expected an {ARCH} artifact at {path}")


def linked_paths(binary, is_library):
    lines = output("otool", "-L", binary).splitlines()
    return [line.strip().split(" (compatibility version", 1)[0] for line in lines[2 if is_library else 1:]]


def rpaths(binary):
    lines = output("otool", "-l", binary).splitlines()
    for index, line in enumerate(lines):
        if line.strip() == "cmd LC_RPATH":
            entry = lines[index + 2].strip()
            yield entry.removeprefix("path ").rsplit(" (offset", 1)[0]


def is_system(path):
    return path.startswith(("/usr/lib/", "/System/Library/"))


def runtime_libraries(prefix, frameworks, binary, helpers, licenses):
    copies = {}
    queue = [(entry, False) for entry in (binary, *helpers)]
    for current, is_library in queue:
        edits = []
        has_runtime_dependencies = False
        for reference in linked_paths(current, is_library):
            if is_system(reference):
                continue
            has_runtime_dependencies = True
            name = Path(reference).name
            if reference.startswith("@rpath/"):
                source = prefix / "lib" / name
            elif reference.startswith("/") and name.endswith(".dylib"):
                source = Path(reference)
            else:
                raise RuntimeError(f"Unsupported runtime dependency {reference}")
            source = source.resolve(strict=True)
            installed = frameworks / name
            if name in copies and copies[name] != source:
                raise RuntimeError(f"Multiple runtime dependencies named {name}")
            if name not in copies:
                copies[name] = source
                shutil.copy2(source, installed)
                installed.chmod(0o755)
                assert_arch(installed)
                queue.append((installed, True))
                for filename in ("LICENSE", "LICENSE.txt", "COPYING"):
                    notice = source.parent.parent / filename
                    if notice.is_file():
                        shutil.copy2(notice, licenses / f"{name}-{filename}.txt")
            portable = f"@rpath/{name}"
            if reference != portable:
                edits.extend(["-change", reference, portable])
        if is_library:
            edits.extend(["-id", f"@rpath/{current.name}"])
        current_rpaths = list(rpaths(current))
        for path in current_rpaths:
            if not is_system(path) and path != "@executable_path/../Frameworks":
                edits.extend(["-delete_rpath", path])
        if not is_library and has_runtime_dependencies and "@executable_path/../Frameworks" not in current_rpaths:
            edits.extend(["-add_rpath", "@executable_path/../Frameworks"])
        if edits:
            run("install_name_tool", *edits, current)
    for path in frameworks.iterdir():
        run("codesign", "--force", "--sign", "-", path)
    for helper in helpers:
        run("codesign", "--force", "--sign", "-", helper)


def app_info(destination):
    info = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
    series, patch = info["CFBundleShortVersionString"].rsplit(".", 1)
    if "SHEPRDR_MAC_RUN_BASE" in os.environ:
        # Both architectures and any retries share the same workflow number.
        base = int(os.environ["SHEPRDR_MAC_RUN_BASE"])
        build = int(os.environ["GITHUB_RUN_NUMBER"])
    else:
        base = int(info["CFBundleVersion"])
        previous = destination / "Contents/Info.plist"
        build = base + 1
        if previous.is_file():
            prior = plistlib.loads(previous.read_bytes())
            if prior.get("CFBundleIdentifier") == info["CFBundleIdentifier"]:
                build = max(build, int(prior["CFBundleVersion"]) + 1)
    if build <= base:
        raise ValueError("Mac build number must exceed the configured base")
    info["CFBundleShortVersionString"] = f"{series}.{int(patch) + build - base}"
    info["CFBundleVersion"] = str(build)
    return info


def bundle(prefix, destination, executable, helper, swift_checkout):
    if destination.suffix != ".app" or destination.exists() and not destination.is_dir():
        raise RuntimeError("Bundle output must be an .app directory")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent, prefix=".sheprdr-build-") as work:
        staging = Path(work) / "Sheprdr.app"
        contents = staging / "Contents"
        macos = contents / "MacOS"
        helpers = contents / "Helpers"
        frameworks = contents / "Frameworks"
        licenses = contents / "Resources" / "Licenses"
        for directory in (macos, helpers, frameworks, licenses):
            directory.mkdir(parents=True)
        (contents / "Info.plist").write_bytes(plistlib.dumps(app_info(destination)))
        shutil.copy2(ROOT / "assets" / "icon" / "Sheprdr.icns", contents / "Resources" / "Sheprdr.icns")
        app_executable = macos / "Sheprdr"
        app_helper = macos / "cliphub-mac"
        moonlight = helpers / "sheprdr-moonlight-helper"
        for source, target in [
            (executable, app_executable),
            (helper, app_helper),
            (prefix / "bin" / moonlight.name, moonlight),
        ]:
            shutil.copy2(source, target)
            target.chmod(0o755)
            assert_arch(target)
        for name, notice in [
            ("Sheprdr", ROOT / "LICENSE"),
            ("freerdp", ROOT / "vendor/src/freerdp/LICENSE"),
            ("moonlight-common-c", ROOT / "vendor/src/moonlight-common-c/LICENSE.txt"),
            ("enet", ROOT / "vendor/src/moonlight-common-c/enet/LICENSE"),
            ("nanors", ROOT / "vendor/src/moonlight-common-c/nanors/LICENSE"),
            ("opus", prefix / "share" / "licenses" / "opus" / "COPYING"),
            ("TOMLDecoder", swift_checkout / "LICENSE.md"),
        ]:
            shutil.copy2(notice, licenses / f"{name}.txt")
        runtime_libraries(prefix, frameworks, app_executable, (app_helper, moonlight), licenses)
        run("codesign", "--force", "--sign", "-", staging)
        run("codesign", "--verify", "--deep", "--strict", staging)
        backup = Path(work) / "previous.app"
        if destination.exists():
            destination.rename(backup)
        try:
            staging.rename(destination)
        except OSError:
            if backup.exists():
                backup.rename(destination)
            raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, required=True)
    commands = parser.add_subparsers(dest="command", required=True)
    xc = commands.add_parser("xcframeworks")
    xc.add_argument("destination", type=Path)
    app = commands.add_parser("bundle")
    app.add_argument("destination", type=Path)
    app.add_argument("executable", type=Path)
    app.add_argument("helper", type=Path)
    app.add_argument("swift_checkout", type=Path)
    args = parser.parse_args()
    if args.command == "xcframeworks":
        xcframeworks(args.prefix, args.destination)
    else:
        bundle(args.prefix, args.destination, args.executable, args.helper, args.swift_checkout)


if __name__ == "__main__":
    main()
