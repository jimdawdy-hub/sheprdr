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

For the next check, show a changing counter in the disposable terminal. After each fresh reconnect and manual login, confirm the receiver has focus from inside the guest. At the same elapsed time after login, compare trials with and without resizing. Record whether Thincast shows the current counter and whether the receiver gets the complete first marker. Keep VM104's connection open.
