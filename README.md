# Sheprdr

Sheprdr is a planned macOS workspace for Jim's two KDE desktops, his Omarchy desktop, and the Cotal agents he follows. The native design keeps three live sessions in one window. Click a desktop to type, use Command-Shift-Return to zoom it, and use the Mac tile to return to local work. The Mac tile also shows local and unmapped agents. Copying text shares it with the focused guest by default.

**Start with the implementation handoff.** It contains the accepted architecture, controlling build rules, task assignments by model class, and the tests that close each phase. This checkout contains the plan and example configuration. Implementation starts by comparing the intended workflow with the installed Thincast and Moonlight clients. [Implementation handoff](ARCHITECTURE.md) · [Phase and model assignments](ARCHITECTURE.md#phase-and-model-assignments)

The sample names VM100 and VM104 for RDP and VM103 for Sunshine. It uses the Mac's SSH configuration for clipboard transport and the `main` Cotal space for read-only presence. Choose the agent destinations for your own workspace. [Example configuration](config.example.toml)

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
