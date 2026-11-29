# Sheprdr

Native macOS multi-VM remote desktop mosaic + out-of-band text clipboard + Cotal agent status cockpit.

## What It Is
- **4-Tile Launch Grid:** Static Mac anchor tile (click to hide/switch to macOS desktop) + live KDE `xrdp` tiles + Omarchy (Sunshine/Moonlight) tile.
- **Click-to-Focus & Hotkey Zoom:** Click any tile to route raw OS keyboard/mouse input to that machine; press the reserved host hotkey (`Cmd+Shift+Enter`) to zoom the active tile full-screen and back—with **no dynamic resolution thrashing** (`DISPLAYCONTROL` disabled; GPU downscales in Metal/`AVSampleBufferDisplayLayer`).
- **Out-of-Band Text Clipboard (`cliphub`):** Plain UTF-8 text sync over Tailscale/LAN (`NSPasteboard` ↔ `xclip` on KDE / `wl-copy` on Omarchy). RDP `CLIPRDR` and Moonlight clipboard channels are **disabled** to eliminate protocol deadlocks.
- **Cotal Status Pills:** Watches Cotal presence (`idle` / `working` / `waiting`) and lights up the corresponding VM tile border when an agent on that box needs attention.

## Docs
- See [ARCHITECTURE.md](./ARCHITECTURE.md) for the repo layout, build pipeline, component boundaries, and known landmines.
- See [config.example.toml](./config.example.toml) for tile, hotkey, clipboard, and Cotal configuration.
