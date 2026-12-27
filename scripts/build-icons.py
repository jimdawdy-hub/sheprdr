#!/usr/bin/env python3
"""Regenerate the icon files in assets/icon from sheprdr.svg with macOS's sips and iconutil."""

from pathlib import Path
import struct
import subprocess
import tempfile

ICONS = Path(__file__).resolve().parent.parent / "assets" / "icon"
VIEW_BOX = 'viewBox="88 88 848 848"'
MAC_VIEW_BOX = 'viewBox="0 0 1024 1024"'  # Mac icons keep a wider transparent margin.
ICO_SIZES = (16, 24, 32, 48, 64, 128, 256)


def render(size, target, view_box=VIEW_BOX):
    source = target.with_suffix(".svg")
    svg = (ICONS / "sheprdr.svg").read_text()
    if VIEW_BOX not in svg:
        raise RuntimeError(f"Expected {VIEW_BOX} in sheprdr.svg")
    source.write_text(svg.replace(VIEW_BOX, f'{view_box} width="{size}" height="{size}"'))
    subprocess.run(["sips", "-s", "format", "png", source, "--out", target], check=True, stdout=subprocess.DEVNULL)
    source.unlink()
    return target.read_bytes()


def ico(images):
    offset = 6 + 16 * len(images)
    entries = b""
    for size, png in images:
        entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(png), offset)
        offset += len(png)
    return struct.pack("<HHH", 0, 1, len(images)) + entries + b"".join(png for _, png in images)


def main():
    with tempfile.TemporaryDirectory() as work:
        work = Path(work)
        iconset = work / "Sheprdr.iconset"
        iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            # iconutil whitens the translucent edges of 1x icons below 128. macOS scales down the 2x images.
            if size >= 128:
                render(size, iconset / f"icon_{size}x{size}.png", MAC_VIEW_BOX)
            render(size * 2, iconset / f"icon_{size}x{size}@2x.png", MAC_VIEW_BOX)
        subprocess.run(["iconutil", "-c", "icns", iconset, "-o", ICONS / "Sheprdr.icns"], check=True)
        images = [(size, render(size, work / f"{size}.png")) for size in ICO_SIZES]
    (ICONS / "sheprdr.ico").write_bytes(ico(images))
    (ICONS / "sheprdr-256.png").write_bytes(images[-1][1])


if __name__ == "__main__":
    main()
