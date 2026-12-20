# Sheprdr changelog

## [v.0.0.2](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v.0.0.2) (2026-12-20)

### Desktop rendering

- Sheprdr pauses drawing when you minimize or fully cover the window, zoom another desktop, or scroll a tile out of view. Connection monitoring and disconnect controls stay active.
- RDP resumes with its latest image. Moonlight discards queued video while hidden and requests a fresh keyframe when visible again.

### Clipboard

- **Settings → Clipboard** adds Shared, Mac → Guest, and None. **Help → Clipboard Help** explains setup and shortcuts.
- **New workspaces default to Shared.** New plain-text copies can reach the Mac and every guest with a connected clipboard helper. Existing focused profiles keep their behavior until you change modes.
- Use **Command–V** to paste Mac text into the focused desktop. Use **Command–Shift–V** for RDP terminals that expect Control–Shift–V.

### Setup and connections

- First-run VM Setup adds manual entry, network discovery, and connection tests. The Cotal sidebar can be hidden, and you can edit shortcuts in Settings.
- RDP can remember a self-signed certificate after approval and offer a new sign-in when authentication fails. Sheprdr retires ended sessions before reconnecting.

[Compare changes since v.0.0.1](https://github.com/jimdawdy-hub/sheprdr/compare/v.0.0.1...v.0.0.2)

## [v.0.0.1](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v.0.0.1) (2026-11-30)

The first Intel Mac alpha brought RDP desktops and a Sunshine stream into one workspace. It included keyboard and pointer routing, zoom, Return to Mac, a read-only Cotal roster, and plain-text clipboard sharing.

[First alpha acceptance results](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7265123596)
