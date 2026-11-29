# Sheprdr Architecture & Critique Spec

> **Status:** Pre-implementation blueprint (v0.1). Designed for multi-model architectural critique before code generation.

## 1. Non-Goals (Intentional Scope Cuts)
- **No Herdr / terminal multiplexer embedding:** Agents already run inside terminal windows on each VM's desktop. Clicking a VM tile reaches both terminals and GUI apps.
- **No dynamic remote resolution resizing (`DISPLAYCONTROL`):** Each VM runs at a fixed logical resolution. The macOS compositor scales textures in GPU for the 2x2 grid vs. full-screen zoom.
- **No rich clipboard / file transfer:** Plain UTF-8 text only. RDP `CLIPRDR` and Moonlight clipboard channels are **hard-disabled**.
- **No `Cmd` ↔ `Ctrl` key remapping:** Raw OS keybindings per pane. Only reserved host hotkeys are intercepted locally.
- **No live macOS screen capture:** The Mac tile is a static anchor/screenshot; clicking it hides/minimizes Sheprdr (or switches macOS Spaces) to return to the local desktop.

---

## 2. Repository Layout

```text
sheprdr/
├── app/
│   └── Sheprdr/                     # Native macOS App (Swift + AppKit/SwiftUI + Metal)
│       ├── Shell/                   # 2x2 Mosaic layout, full-screen zoom transitions, Mac anchor tile
│       ├── Tiles/                   # Tile protocol + RDPView / MoonlightView / MacAnchorView
│       ├── Input/                   # Global/local NSEvent tap, reserved host hotkeys, stuck-key flusher
│       ├── Cotal/                   # Cotal roster/presence client + tile badge state machine
│       └── Clipboard/               # Embedded client or IPC to local cliphub daemon
├── bridges/                         # Thin C / Obj-C++ FFI shims (minimal surface area)
│   ├── freerdp-bridge/              # Wraps MacFreeRDP/libfreerdp -> CVPixelBuffer + raw input
│   └── moonlight-bridge/            # Wraps libmoonlight-common-c + VideoToolbox -> CVPixelBuffer + raw input
├── cliphub/                         # Standalone Go (or Rust) plain-text clipboard sync daemon
│   ├── cmd/cliphub-mac/             # NSPasteboard watcher + WebSocket hub
│   ├── cmd/cliphub-linux/           # xclip (KDE xrdp) + wl-clipboard (Omarchy Hyprland) agent
│   └── internal/sync/               # Echo-loop prevention (SHA-256 hash + origin ID + monotonic seq)
├── scripts/
│   └── build-deps.sh                # Builds/pins vendor C libs into .xcframeworks before Xcode/SwiftPM
├── vendor/                          # Git-ignored third-party sources & compiled .xcframeworks
├── config.example.toml              # Tile definitions, hotkeys, clipboard & Cotal mapping
├── ARCHITECTURE.md
└── README.md
```

---

## 3. Build Pipeline (Two-Stage, Deterministic)

Do **not** let Xcode or SwiftPM compile FreeRDP/Moonlight CMake trees directly—that is the #1 source of linker/header thrash.

### Stage 1: Native C/C++ Dependencies (`scripts/build-deps.sh`)
1. Pin exact upstream commits/tags in `scripts/build-deps.sh`:
   - `FreeRDP` (built with `-DWITH_CLIENT_MAC=ON` or `libfreerdp` + `libwinpr`, `-DCHANNEL_CLIPRDR=OFF` or runtime disabled, H.264/VideoToolbox enabled).
   - `moonlight-common-c` + Apple VideoToolbox/Metal decode shim (extracted from `moonlight-ios` / `moonlight-qt` rather than written from scratch).
   - Transitive deps (`openssl`, `ffmpeg`, `opus`, `enet`) pinned via Homebrew or static CMake superbuild for `arm64-apple-darwin`.
2. Package outputs into `vendor/xcframeworks/` (`FreeRDPBridge.xcframework`, `MoonlightBridge.xcframework`) with clean C header umbrellas (`module.modulemap`).
3. **Gate:** Stage 1 must produce a green compile of a blank Swift window importing both modules before any UI or input code is written.

### Stage 2: Application & Daemon Builds
- **macOS App (`app/Sheprdr`):** SwiftPM / XcodeGen (`project.yml`) linking against `vendor/xcframeworks/`. Outputs `Sheprdr.app`.
- **Clipboard Daemon (`cliphub/`):** Single static Go binary per platform:
  - `cliphub-mac` (`darwin/arm64`, can run embedded or as a `launchd` agent).
  - `cliphub-linux` (`linux/amd64` and `linux/arm64`, deployed to KDE `xrdp` VMs and Omarchy via `systemd --user`).

---

## 4. Component Boundaries & Interfaces

Every component talks across a narrow, explicit boundary so subsystems can be tested or replaced independently:

### A. `TileRenderer` (Swift Protocol) ↔ `bridges/*`
- **Owned by Bridge (C/Obj-C++):** Network session lifecycle, H.264/HEVC decode into `CVPixelBuffer`, sending pointer/keyboard events, tearing down cleanly on disconnect.
- **Owned by Swift Shell:** `CAMetalLayer` / `AVSampleBufferDisplayLayer` presentation, aspect-fit GPU scaling (2x2 grid vs. full-screen), focus border, Cotal status overlay.
- **Boundary Rule:** Bridges never create `NSWindow`s, never manage focus, and never touch `NSPasteboard`. They only push `CVPixelBuffer` frames and accept normalized `(x, y)` mouse + raw keycode events.

### B. `InputRouter` (Swift)
- Maintains `activeTileID: TileID?` and `pressedKeysByTile: [TileID: Set<UInt16>]`.
- Intercepts **only** configured host hotkeys (e.g., `Cmd+Shift+Enter`, `Cmd+Shift+M`) before forwarding.
- **Focus-Loss Flush:** Whenever `activeTileID` changes (click, zoom, or hide), `InputRouter` immediately dispatches synthetic `keyUp` events for every key currently in `pressedKeysByTile[oldTileID]`.

### C. `cliphub` (Out-of-Band Text Clipboard)
- **Protocol:** WebSocket over Tailscale/LAN carrying `{ origin_id, seq, sha256, utf8_text }`.
- **Echo-Loop Guard:** Each node stores `lastAppliedHash`. When `xclip`/`wl-paste`/`NSPasteboard` fires a change event whose SHA-256 matches `lastAppliedHash`, it is ignored.
- **Wayland vs. X11:** `cliphub-linux` auto-detects `$WAYLAND_DISPLAY` (`wl-copy` / `wl-paste --watch` via `wlr-data-control`) vs. `$DISPLAY` (`xclip -selection clipboard`).

### D. `CotalWatcher` (Swift)
- Connects to Cotal (read/presence listener) and polls/subscribes to roster + `status` (`idle`, `working`, `waiting`) + `activity`.
- Maps agent → tile via config (`prefix` e.g. `claude@vm1` → `vm1`, or `channel` e.g. `#vm1`).
- Emits `TileBadgeState` to the Swift Shell. Clicking a `waiting` badge focuses that tile (and optionally zooms it).

---

## 5. Potential Landmines (Critique Targets)

1. **Multi-Stream Decode & Encode Load:**
   - Decoding 3–4 H.264 streams on Apple Silicon VideoToolbox is cheap, *but* software-encoding 3 idle KDE `xrdp` desktops on the Proxmox host is not.
   - *Mitigation to evaluate:* Does `xrdp` + `libfreerdp` support frame-rate/update throttling when a tile is unfocused, or should unfocused RDP tiles drop to `GFX`/RFX low-FPS polling?

2. **Moonlight Pairing & Session Setup Complexity:**
   - `libmoonlight-common-c` only handles the *stream*, not Sunshine's HTTPS pairing/PIN handshake, RTSP session setup, or app-list XML.
   - *Mitigation to evaluate:* Porting the pairing/RTSP layer from `moonlight-ios` vs. calling a tiny helper/CLI for initial pairing and only embedding the stream in Sheprdr.

3. **macOS Keyboard Capture vs. System Shortcuts:**
   - Standard `NSView.keyDown` does **not** reliably receive `Cmd+Tab`, `Cmd+Space`, or `Ctrl+Arrow` (Spaces) without a `CGEventTap` (which requires Accessibility permissions).
   - *Decision needed:* Should Sheprdr use `CGEventTap` when a VM tile is focused (so `Cmd+Tab` / `Super` go to Linux/Omarchy, except the reserved `zoom_hotkey`), or stick to standard `NSEvent` local monitoring?

4. **X11 `xrdp` Clipboard Ownership Races:**
   - On X11/KDE, `xclip` forks a background process to serve `CLIPBOARD` selection requests until another app claims ownership. Rapid copy-paste bursts can leave zombie `xclip` processes or race if not managed via `xsel` or direct X11 `XSetSelectionOwner` / `clipnotify`.

5. **Focus-Follows-Mouse vs. Click-to-Focus:**
   - In a 2x2 grid, accidental cursor drift across tile borders will steal focus if hover-focus is used. Strict click-to-focus is safer, *except* scroll-wheel events—decide whether scrolling over an unfocused tile scrolls it or is ignored.

6. **Cotal Identity Mapping Drift:**
   - If an agent connects to Cotal without the `@vm` suffix (or from a tmux session where hostname isn't obvious), `CotalWatcher` won't know which tile to light up. Needs a deterministic fallback (e.g., unmatched agents appear in a global top bar).
