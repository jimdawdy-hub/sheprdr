# Sheprdr changelog

## [v.0.3.13](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.3.13) (2026-12-30)

Mac only. The Linux app hasn't changed since v0.3.4. Versions 0.3.5 to 0.3.12 were test builds.

### Upgrading

- macOS asks you to allow the new version and to approve each saved password again.

### Mac

- **Sound from RDP desktops plays smoothly when it arrives unevenly or in bursts.** Earlier versions could stutter or sound like an echo, for example during a video on a Windows PC. Sheprdr now keeps about 60 ms of sound in reserve, so you hear it slightly later than before. A long network pause can still cause a gap. Sunshine desktops are unchanged.

### Not checked yet

- The fix was checked by ear from one Intel Mac, with a video on a Windows PC. Nobody has listened to it on an Apple Silicon Mac.

## [v.0.3.4](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.3.4) (2026-12-29)

### Upgrading

- The Arch package now includes the Mac camera receiver. It stays off until you enable it. The Linux app can't share the Linux computer's own camera or microphone yet.
- macOS asks you to allow the new version and to approve each saved password again.
- To use the microphone or camera, turn it on for new RDP connections in **Settings → Audio & Video**, then reconnect the desktop.

### Mac

- **Share your Mac's camera with an RDP desktop** (experimental). Choose the camera and quality in **Settings → Audio & Video**, then click the camera on the desktop's tile. The desktop sees it as **Sheprdr Camera**.
- **Share your Mac's microphone with an RDP desktop** (experimental), with echo cancellation, a local level test and optional shortcuts.
- Both start off and ask before sharing. **Stop All** in the banner ends both, and so does locking the Mac, switching users or sleeping.
- **Connection Doctor** shows microphone and camera activity, including pictures requested, sent and refused.
- **About Sheprdr** now shows a different version for each build.

### Arch Linux desktops you connect to

- [Set up the receiver](docs/media-passthrough.md#receive-the-mac-camera-on-arch-linux) once to use your Mac's camera in Zoom over xrdp. You can stop sharing and share again from the Mac without reopening anything on Linux.

### Not checked yet

- Camera sharing has been used by hand from one Intel Mac, in Windows Camera and Zoom on Windows 11 and in Zoom on Arch Linux. Nobody has tried it from an Apple Silicon Mac.
- On other Macs, the Windows Camera app may show no picture even if Zoom works.
- The Linux receiver has not been checked after a fresh login.
- Microphone sharing passed hands-on checks from one Intel Mac to an Arch Linux desktop, including a Zoom self test. No check with a Windows desktop or from an Apple Silicon Mac is recorded yet.

## [v.0.3.0](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.3.0) (2026-12-27)

### Upgrading

- **Arch Linux and Omarchy now have a package.** Follow [Install on Arch Linux or Omarchy](README.md#install-on-arch-linux-or-omarchy).
- **The Mac app works the same as in v0.2.0.** You can keep v0.2.0. If you install v0.3.0, macOS asks you to allow it and to approve each saved password again.

### Linux

- Add, edit and remove desktops in **Setup**, scan for ones that announce themselves on your network, and test a connection before saving.
- See all your desktops in Grid, Hero or Split layouts. Zoom one, pop it out into its own window, or press **Ctrl+Alt+K** to find one by name.
- Save groups of desktops as named workspaces.
- Copy and paste text and pictures between Linux and an RDP desktop. **Ctrl+Alt+V** sends your copy and pastes it. **Ctrl+Alt+P** does the same in a terminal.
- Listen to the desktops you choose.
- Sheprdr reconnects after a network drop or sleep. **Connection Doctor** explains why a desktop will not connect.
- Type or paste into several desktops at once with **Broadcast**, watch a desktop without controlling it, and copy a full-resolution screenshot.
- Upload files, see how busy a host is, restart a service, or wake a computer.
- Show the optional Cotal roster.

## [v.0.2.0](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.2.0) (2026-12-27)

### Upgrading

- **Choose the right download.** There are now separate versions for Apple Silicon and Intel Macs. The [installation guide](README.md#install-on-the-mac) shows how to tell which you have.
- **macOS blocks the first launch.** Sheprdr is not notarized. Use **Open Anyway** in **System Settings → Privacy & Security**. You do this once for each version.
- **Enter each saved RDP password once more.** Saved passwords now belong to one approved server.
- **Enlarged RDP desktops keep their configured size.** To request the window's pixels again, select **Fit resolution to zoom, Hero and pop-out windows** in VM Setup.

### Changes

- Sheprdr now runs on Apple Silicon Macs as well as Intel, on macOS 14 or later.
- On Mac, **Command–V** now pastes into Sunshine desktops that use the SSH clipboard helper, including Linux terminals. Sheprdr waits until the text is on the guest clipboard before it pastes. The helper on the guest does not need an update.
- On Mac, clicking a tile’s clipboard icon now shows whether the text arrived.
- On Mac, **Fit resolution to zoom, Hero and pop-out windows** is now off by default, so text stays readable on laptop screens. This also applies to saved RDP desktops that never changed the option. Select it in VM Setup to turn it on.
- Sheprdr now has an app icon on Mac and Linux.
- On Linux, run `cmake --install desktop/build --component menu --prefix ~/.local` from the repository root after building to add Sheprdr to your app menu.
- On Mac, if you change the password for the same RDP account in VM Setup while certificate approval is pending, **Trust & Connect** uses the new password and saves it only if you selected **Save password in Keychain**.
- On Mac, saved RDP passwords now belong to the approved server certificate, host, port and user. Reenter your password once after upgrading or replacing the certificate. Sheprdr leaves earlier Keychain entries untouched.
- With scroll bars always shown, long names in the Mac sidebar no longer run under the scroll bar.
- The Mac client now rejects unknown Sunshine server states before launching or resuming a stream.

## [v.0.1.0](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.1.0) (2026-12-27)

### Upgrading

The app is the same Intel Mac build 3 as the December 26 prerelease. If you already installed it, you can keep it. The source package now uses example names in the documentation, sample configuration and tests.

- **Cotal is off by default.** Existing agent assignments stay in the file. To start the watcher, open **Settings → Integrations**, enable Cotal and save. The workspace also works without a `[cotal]` section.
- **Clipboard preferences carry forward.** The four v.0.0.2 modes still work, including `none` and `mac_to_guest`. New workspaces default to `focused`. If your existing profile uses `shared`, new copies can reach every connected clipboard peer, now including native RDP peers without SSH.
- Audio starts muted. SSH telemetry is opt-in. For source builds, install Opus and rerun `make native-deps` to build the display and audio channels.

### Workspace and input

- Switch among a uniform grid, Hero with a filmstrip, a pinned pair and resizable pop-out windows. Drag to reorder, double-click to rename, hide offline hosts and save named workspaces.
- Use **⌘K** to open the command palette and **⌘1–9** to focus a visible desktop. Broadcast keyboard input and explicit pastes only to checked desktops. Press Escape to release them all.
- With Cotal enabled, assign agents from tile menus and inspect warnings, stale data and observer status from the sidebar.

### Remote desktops

- Connect to Windows Remote Desktop, GNOME Desktop Sharing, KDE Plasma or xrdp with a hostname and port. Check the service and network path in Connection Doctor. Credential and certificate failures pause automatic reconnects.
- Discovery and Connect now offer the same TLS and standard NLA options. This fixes a sign-in failure on KRdp 6.7.4 while preserving certificate checks.
- For KDE Plasma with FreeRDP 3, use KRdp 6.4 or later. KRdp 6.3.5 can show video while ignoring key presses. [KDE’s keyboard fix](https://github.com/KDE/krdp/commit/0fcf4e51e4683d9253ad226c3d8b663651cec9e0)
- Saving a corrected RDP password in VM Setup clears the previous sign-in error for that account. Choose **Reconnect** to try again.
- RDP updates a display layer from new framebuffer revisions, requests resolution changes when supported, and shares text and images through the native clipboard channel.
- A late RDP reply no longer overwrites a newer Mac copy. Targeted clipboard pushes ignore identical replies, and Sunshine cancels a queued push if the Mac clipboard changed after the click.
- Each Sunshine stream runs in its own signed helper. Disconnecting one desktop leaves the others running. Use tile speakers or **Audio Follows Focus** to play audio from RDP or Sunshine.
- Disconnecting a desktop stops queued input and clipboard requests before background cleanup finishes.
- Removing a broadcast target, switching workspaces or quitting no longer briefly restores automatic sharing to departing desktops.
- Copy an original-resolution screenshot or request an alert when a desktop changes or becomes idle.

### Host tools

- Drop files onto a desktop with SSH and SFTP configured. Confirm the destination before transfer. Each drop requires unique filenames. Progress counts completed files. Only completed uploads replace matching filenames. An interruption can leave a hidden `.sheprdr-<id>.part` file.
- Open SSH in Terminal, request Linux CPU, memory and GPU readings, confirm an xrdp or Sunshine service restart, or send a Wake-on-LAN packet to a configured adapter.

[Installation and limits](README.md) · [Compare with v.0.0.2](https://github.com/jimdawdy-hub/sheprdr/compare/v.0.0.2...v0.1.0)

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
