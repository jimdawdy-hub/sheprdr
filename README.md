# Sheprdr

Sheprdr is an Intel macOS workspace for two KDE desktops, an Omarchy desktop, and the Cotal agents you follow. The native app presents three sessions in one window. Select **Focus** or a mapped Cotal card to type into a desktop. The example config uses Control-Option-Shift-Z to zoom and Control-Option-Shift-M to return to the Mac tile.

The implementation handoff describes the transport design and the graphical checks for the alpha. The companion remains available for trials with the installed Thincast and Moonlight clients. [Implementation handoff](ARCHITECTURE.md) · [Companion graphical results](https://github.com/jimdawdy-hub/sheprdr/pull/2#issuecomment-7259689679)

The sample names VM100 and VM104 for RDP and VM103 for Sunshine. It uses the Mac's SSH configuration for clipboard transport and the `main` Cotal space for read-only presence. Choose the agent destinations for your own workspace. [Example configuration](config.example.toml)

## Build and run the native app

On an Intel Mac with macOS 14 or later, use Swift 6, Go 1.25 or later, Python 3.9 or later, CMake, pkg-config, and OpenSSL 3. Use the Apple command line tools or Xcode. The build uses the OpenSSL prefix from Homebrew or `OPENSSL_ROOT_DIR`. RDP and Moonlight build from pinned sources.

```sh
make native-deps
make test-native
make package-mac
app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --check-config config.example.toml
```

Save a configured copy as `~/.config/sheprdr/config.toml` and open `app/.build/Sheprdr.app` in Finder. To try a different configuration, run `app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --native /path/to/test.toml`.

For each RDP tile, verify the xrdp server certificate fingerprint through a trusted host session and set `certificate_sha256` if needed for your server's certificate. The optional `username` prefills the prompt. Select **Save in Keychain** to reuse credentials for that user and endpoint. To connect Omarchy for the first time, approve the displayed PIN in Sunshine. Pairing is stored in Keychain and subsequent connections reuse it. Shift-Control-Option-Q disconnects the focused Moonlight stream while preserving the guest desktop.

The build produces two Intel XCFrameworks in `vendor/xcframeworks`, links the app from their Intel slices, embeds its runtime libraries, and ad-hoc signs the bundle. The bundle includes dependency notices, including the Moonlight common library's GPLv3 license. Public distribution requires a separate licensing and signing decision.

### Measure the native workspace

After validating a Finder launch, use the same signed bundle and configuration for the measurements in the implementation handoff.

```sh
SHEPRDR_FRAME_STATS=1 app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --native /path/to/test.toml 2>frame-statistics.log
```

The app emits a `native_frame_stats` JSON record about once a second for each visible, ready guest. Use the difference between the first and last counters over each idle or active interval. Use `uptime` for the elapsed seconds and verify that `generation` and, for Moonlight, `rendererEpoch` match across the interval.

- RDP reports distinct framebuffer revisions drawn and earlier revisions coalesced before drawing. Damage from a coalesced revision remains in the framebuffer.
- Moonlight reports submitted samples and frame-number gaps between submissions. Those gaps can occur anywhere before the renderer, including during keyframe recovery. On macOS 14.4 and later, the renderer also reports its total frames and drops. Subtract `renderer.dropped` from `renderer.frames` for the AVFoundation presentation count.

### Clipboard setup

Build the Linux helper on a compatible Linux amd64 system with Go, a C compiler, pkg-config, and X11, XFixes, and Wayland client development files.

```sh
make package-linux
install -Dm755 cliphub/bin/cliphub-linux "$HOME/.local/bin/cliphub-linux"
```

In a terminal inside each intended graphical login, run the corresponding owner. Use `x11` on each KDE xrdp desktop and `wayland` on the Omarchy desktop. The Wayland owner uses a compositor with `ext-data-control-v1` and one seat. Keep the owner running for the duration of the trial.

```sh
printf '%s\n' "$XDG_SESSION_ID"
~/.local/bin/cliphub-linux owner x11
# In the Omarchy graphical login, use: ~/.local/bin/cliphub-linux owner wayland
```

Set the remote tile's `clipboard_session` to that login ID, particularly when a console and an xrdp login coexist. If the field is absent, there must be exactly one live registered owner of the correct display kind. The Mac uses each tile's `ssh_target` and verifies the SSH host key through OpenSSH. The SSH process relays clipboard data to the registered owner.

In `focused` mode, new text is shared between the Mac and the focused guest. Click **Send current Mac text** to send text copied before selecting a desktop. Set `mode = "shared"` only when all clipboard-enabled tiles should receive copies. A tile can continue streaming while its clipboard owner or SSH connection is unavailable.

To exercise the Wayland backend in the Go suite, set `SHEPRDR_WAYLAND_TEST_DISPLAY` to the absolute socket path of a disposable compositor under `/tmp`. The test uses `wl-copy` and `wl-paste` to verify selection ownership and data transfer.

## Companion focus trial

Phase 0 selected a companion for the existing Thincast and Moonlight clients. This prototype opens an already connected client window from a trial roster. It uses a local roster fixture while live Cotal observation is still pending. [Phase 0 Mac results](https://github.com/jimdawdy-hub/sheprdr/pull/1#issuecomment-7252770813)

On the Intel Mac, run these commands from the checkout in a graphical session with Accessibility access. The inventory prints the bundle ID and title from each running client window.

```sh
make test-companion companion-trial
app/.build/companion/SheprdrCompanion --list-windows
```

Create a temporary `roster.json` with one entry per guest. Use the exact item from the inventory as `window` for each entry. For example, if the inventory identifies `Desktop` as the VM100 session, use the following row.

```json
[
  {"name": "codex", "window": {"bundleID": "com.thincast.rdc.app", "title": "Desktop"}}
]
```

Run `app/.build/companion/SheprdrCompanion /path/to/roster.json`. Keep both RDP clients open using the Phase 0 clipboard settings. Place a disposable terminal that accepts markers without executing them on each guest.

1. Select a roster row and type a unique marker immediately. Check the intended terminal for the complete marker, including its first character, and verify that the other terminals received nothing.
2. Repeat for all three guests. After each disposable client reconnects to the same guest session, repeat with a fresh marker. Record whether any attempt needed an extra click inside the terminal.
3. While a test window is disconnected, select its roster row and check that the trial reports the missing window. Record any duplicate title or failed focus confirmation.

`Raised` confirms that the client process is frontmost and macOS Accessibility reports the selected window focused. The guest marker supplies the evidence for first-keystroke delivery.

### Graphical results for `e106538`

| Guest | Existing connection | After reconnect |
| --- | --- | --- |
| VM100 (Thincast) | Complete marker | Zero of three markers arrived in the initial run. The trial reported `Raised VM100` and the xrdp session survived. |
| VM104 (Thincast) | Two complete markers with roster selection alone | Pending. The original connection was preserved. |
| VM103 (Moonlight) | Complete marker | Complete marker on a disposable client reconnect. |

The Mac trial reported the missing window while each disposable client was disconnected. Across the VM100 and VM103 trials, zero markers reached a different guest. VM100's `xrdp-sesman` journal recorded a reconnect to display `:10.0` at 08:59:13 UTC on November 29, 2026.

### VM100 reconnect controls

Jim logged in to xrdp manually on each of three fresh Thincast connections. VM100's `xrdp-sesman` journal confirms that all three rejoined the same session on display `:10.0` at 09:32:37, 09:32:57, and 09:33:22 UTC on November 29, 2026. After login and once the terminal was visible, roster selection, a Thincast title-bar click, and a click inside the guest terminal each delivered a complete marker. Roster selection and the title-bar click each worked on their own. Unattended reconnect and keyboard readiness before login remain unverified. VM104 stayed connected throughout.

After login in the title-bar and terminal-click trials, the guest reported the correct terminal focused while its test text was missing from the Thincast view. Resizing restored the visible text before typing. The terminal-click trial returned the window to its previous size. The cause of the initial three missed markers remains open.

### VM100 saved-login checks

The updated Thincast credential rejoined the existing xrdp session automatically after the RDP file-open confirmation. In the first trial the terminal was visible and focused, and the roster-selected window reported `Raised VM100`. The marker missed. Clicking inside the visible terminal delivered the control marker on the same connection. [Saved-login trial](https://github.com/jimdawdy-hub/sheprdr/pull/1#issuecomment-7253987812)

Three further reconnects confirmed the same workaround with VM104 still connected. A title-bar click followed by typing after about 100 ms and roster selection followed by typing after about 750 ms both missed. A click inside the terminal followed by typing after about 100 ms delivered the complete marker. Click-free first-keystroke delivery remains open for VM100. For the companion trial, click inside the visible guest terminal before typing. [Saved-login comparison](https://github.com/jimdawdy-hub/sheprdr/pull/1#issuecomment-7254012154)

## Companion workspace selection

Build with Swift 6 and run the same companion executable. Copy `config.example.toml` to `~/.config/sheprdr/config.toml` for the default launch, or pass a configuration file with `--config`. The window shows one row per configured tile.

```sh
app/.build/companion/SheprdrCompanion --check-config config.example.toml
app/.build/companion/SheprdrCompanion                     # default config
app/.build/companion/SheprdrCompanion --config my.toml    # explicit config
app/.build/companion/SheprdrCompanion /path/to/roster.json  # Phase 0 roster still works
```

`--check-config PATH` validates the file and prints the configured tile IDs, labels, kinds, and titles as JSON.

Set each remote tile's `window_title` to the exact title reported by `--list-windows`. Sheprdr looks up the client window on each click and reports missing or ambiguous matches. The Mac tile returns focus to the local workspace. Use the same marker check for configured rows and the roster fixture.

### Live Cotal roster

A workspace opened from TOML starts a read-only `cotal watch --space main --view roster --json` observer using the executable and space from `[cotal]`. Agent cards show the reported status and activity. Selecting a mapped card uses the same window selection as its tile. Agents without a mapping appear under Mac.

If the observer disconnects, Sheprdr keeps the last known cards, marks them stale, and keeps the workspace buttons available. The observer retries on exit and stops when Sheprdr quits.
