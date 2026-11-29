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

The trial reports macOS window focus. The guest marker supplies the evidence for first-keystroke delivery.
