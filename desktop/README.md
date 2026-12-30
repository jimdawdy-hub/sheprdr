# Sheprdr for Linux

This is the Qt 6 version of Sheprdr for Linux. Sheprdr code in this directory uses GPL-3.0-only.
The [Hyprland lock protocol](protocols/hyprland-lock-notify-v1.xml) includes its own license.
The existing Sheprdr bridges and Mac app retain their original licenses.

## Install on Arch Linux

Use an up-to-date x86-64 Arch or Omarchy system. The build links to the
distribution's Qt and FFmpeg versions. Choose a recent build after a major
system upgrade. Pacman checks the FFmpeg and ICU library versions. If an
upgrade needs newer libraries, remove the old package, complete the system
upgrade and install an updated build. Keep dependency checks enabled.

1. Download `sheprdr-0.3.4-1-x86_64.pkg.tar.zst` from the
   [v0.3.4 release](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.3.4) and
   [check it against `SHA256SUMS`](../README.md#install-on-arch-linux-or-omarchy).
   To try an unreleased change, sign in to GitHub and download the Arch
   artifact from a successful run of the
   [Linux workflow](https://github.com/jimdawdy-hub/sheprdr/actions/workflows/linux.yml)
   on a branch you trust.
2. Open the `.pkg.tar.zst` file with a graphical package installer such as
   Pamac if you have one, review the dependencies and approve the install.
   With pacman, open the download folder in a terminal and run
   `sudo pacman -U ./sheprdr-*-x86_64.pkg.tar.zst` with just one package there.
3. Choose **Sheprdr** from the applications menu. The installed launcher uses
   `~/.config/sheprdr/config.toml` or the corresponding directory under
   `XDG_CONFIG_HOME`. To use a different file, run `sheprdr /path/to/config.toml`.
   Builds before the Setup window require an existing workspace. The example
   below shows the format.

If you connect to this Linux desktop from a Mac over xrdp, you can
[enable the camera receiver](../docs/media-passthrough.md#receive-the-mac-camera-on-arch-linux)
to use the Mac's camera in Zoom. The package leaves the receiver off.

**Update** by quitting Sheprdr and installing the newer package with the
same steps. These are standalone build artifacts. Pacman does not fetch
updates for them automatically.

**Remove** Sheprdr in your package manager or run `sudo pacman -R sheprdr`.
This leaves your workspace and saved credentials in place. Package notices
are installed under `/usr/share/licenses/sheprdr/`.

To build the package yourself, install `base-devel` and the dependencies
listed in [PKGBUILD](arch/PKGBUILD). Install `openssl-3` if the system
OpenSSL is version 4. Run `desktop/arch/build.sh` as an
ordinary user from a clean checkout. It builds the pinned libraries, runs
CTest, packages the app with makepkg and checks the extracted result in
`desktop/build/`. No system installation is required for these tests.

## Build and run

Build from the repository root. Use Go 1.25+, CMake 3.22+, a C++20 compiler,
[Qt 6.5+](https://doc.qt.io/qt-6/qnativeinterface-qwaylandapplication.html)
with Widgets, Network, D-Bus, Test and the Wayland plugin, libsecret, libpulse, pkg-config,
OpenSSL 3, Opus, FFmpeg with libavcodec, libavutil, libswscale and libx264,
and the native bridge build dependencies. Tests use `dbus-daemon` and
wayland-server to simulate desktop locks in isolation. The guest test fixture also needs X11 and XFixes
development files. The Wayland adapter needs wayland-client,
wayland-protocols, wayland-scanner and matching Qt GUI private headers to get
the window surface. Rebuild after upgrading Qt.

`make native-deps` builds the pinned FreeRDP 3.33.1 and Moonlight libraries.
CMake downloads the hash-checked toml++ 3.4.0 header on first configure.

```sh
make native-deps
cmake -S desktop -B desktop/build -DCMAKE_BUILD_TYPE=Release
cmake --build desktop/build --parallel 4
ctest --test-dir desktop/build --output-on-failure
QT_QPA_PLATFORM=wayland desktop/build/sheprdr config.toml
```

On X11, omit `QT_QPA_PLATFORM=wayland`. Keep `sheprdr-moonlight-helper`
and `cliphub-desktop` beside `sheprdr`. Pass a path to your existing workspace or start with the
following `config.toml` and replace the example hosts and username.

```toml
[[tiles]]
id = "lab"
label = "Lab"
kind = "rdp"
host = "lab.example"
username = "alex"
port = 3389
width = 1280
height = 720

[[tiles]]
id = "studio"
label = "Studio"
kind = "moonlight"
host = "studio.example"
app = "Desktop"
codec = "h264"
width = 1280
height = 720
fps = 30
```

## Set up desktops

Launch without a path to use an existing `config.toml` in the working
directory or, otherwise, `~/.config/sheprdr/config.toml` (under
`XDG_CONFIG_HOME` if set). Setup opens automatically for an empty workspace.
A new file starts with the Mac starter profile and Linux shortcuts. Sheprdr
writes it only when you save.

1. In **Setup**, enter the address, select RDP or Sunshine and check the
   resolution. For RDP, set the port and optionally a username. For
   Sunshine, use the app name shown by the server.
2. **Scan** lists local desktops advertised through Avahi. It needs
   `avahi-browse` and a running daemon. It does not search address ranges
   or Tailscale. Choose a result to fill in a new profile, or type the
   address directly.
3. **Test Connection** checks for an RDP or Sunshine reply without signing
   in. Choose **Save Profile**, then **Close** and **Connect**. Check the
   certificate or pairing request before approving it.
4. Select an existing entry to edit it. Use **Up** and **Down** to change
   the order. **Remove** hides a profile and **Add Back** restores it.
   Choose **Add** to create a new profile or change protocols.
5. For host tools, enter the SSH target and optional upload folder. Check
   **Show host usage over SSH** only on a trusted Linux host. Wake-on-LAN
   needs the hardware address of the network adapter. **Auto-reconnect**
   overrides the workspace setting for just this profile. Choose **Use
   workspace setting** to remove the override.

After a failed connection, choose **Connection Doctor** on the tile.
It repeats the service check for that desktop and shows the original
error. **Retry** starts a new connection. **Edit Profile** opens the
matching Setup entry. Verify a changed fingerprint independently.
Linux checks the configured desktop service only. It skips the Mac's
separate ping, SSH and Tailscale diagnostics.

**Settings** saves shortcuts, clipboard mode, text size limit and optional
Cotal details. The clipboard and layout shortcuts require their
respective features in the installed build. Saving a change reloads the
workspace and asks before disconnecting active sessions. An outside edit
blocks saving until you reopen the workspace. Sheprdr keeps comments,
unrelated fields and profiles it cannot display.

### Optional Cotal roster

Cotal is off by default. In **Settings → Integrations**, choose **Enable
Cotal**, check the executable and space, then save. Only open trusted
workspace files. When enabled, Sheprdr runs the configured program to watch
the roster. Use an absolute path or a path starting with `~/`.

Select an agent and choose **Assign Agent to Tile** or right-click its row.
Assignments use exact names in `[cotal.agent_tiles]`. Clicking a mapped
agent focuses its visible desktop without connecting it. **Remove
Assignment** leaves the desktop in place.

Click **Cotal Mesh** for the space, last update and connection details.
If the roster goes stale, the last names stay visible and inactive until
a fresh update arrives. **Restart Watch** restarts only the observer.

### Saved workspaces

Choose **Workspaces → Save Current Workspace** to name the current group.
Sheprdr saves the desktop order, including offline tiles, but leaves out
profiles removed in Setup. Enter an existing name to replace that group.
Saving a name or deleting a group leaves your connections in place.

Choose a saved name to show those desktops in order. **All Hosts** brings
back the other profiles. Changing the active group can reload the workspace
and close connections. Review the prompt before saving. If a different app
edited the file, reopen it to see the new settings.

### Add the source build to your menu

To add Sheprdr to your app menu, run the following from the repository root.
The entry starts this build and reads `config.toml` in the repository root.

```sh
cmake --install desktop/build --component menu --prefix ~/.local
```

## Switch desktops

Use **Hosts** to show the sidebar. Click a row to select that desktop or
double-click to connect. Connected desktops come first, followed by ones
that are connecting and then offline. **Offline** collapses the idle tiles.
Use **Ctrl+Alt+1** through **Ctrl+Alt+9** to focus a desktop by position.

| Control | Shortcut | What it does |
| --- | --- | --- |
| Grid | Ctrl+Alt+G | Show all desktops in equal cells. |
| Zoom | Ctrl+Alt+Z | Switch between the selected desktop and the last layout. |
| Hero | Ctrl+Alt+H | Enlarge one desktop. Scroll the filmstrip and click a preview to switch. |
| Split | Ctrl+Alt+S | Show two desktops. Right-click a tile header and choose **Pin for Split** to keep it in the pair. |
| Pop Out | Ctrl+Alt+O | Move the selected desktop to its own window. Close it or use the shortcut again to return it. |
| Find | Ctrl+Alt+K | Type part of a desktop or action name, use the arrow keys, then Enter. Escape cancels. |

These controls scale the configured desktop without changing the remote
resolution. Adjusting the guest resolution to follow the window remains
Mac-only. The clipboard shortcuts use V and P. Linux uses O for pop-out.

## Use the workspace

Sheprdr shows every RDP and Sunshine desktop in file order. Resize the
window to change how many tiles fit across. Scroll to reach more rows.
Scrolling the active picture completely out of view releases guest input.
Connect each tile separately. Click its picture to direct keyboard and pointer input to
it. The green outline shows which tile has focus.

Use **Return to Local** to release the keyboard. The footer shows the keys.
New profiles use **Ctrl+Alt+M**. Older profiles without a `mac_hotkey` use
**Ctrl+Alt+Shift+Z**. Existing Mac shortcuts use Alt for Option and Meta for Command.
On a non-Latin layout, the physical US letter works too. Ctrl+Shift+Space
goes to the selected desktop. Adding Super to the release shortcut sends
the whole combination to the desktop when shortcut forwarding is active.
You can also click outside the picture. Changing focus releases held keys
and buttons.
If the network has already failed, the client can only clear its local
state. Choose **Reconnect** to start a fresh connection manually.

After a network failure, a previously connected desktop retries after
2, 4, 8, 16 and then 30 seconds. Choose **Cancel retry** to stop. After
wake or a network switch, Sheprdr checks that the configured service
answers before reconnecting. It leaves disconnected tiles alone and stops
if it needs a new password, certificate approval or Sunshine pairing.
The build needs Qt DBus. Sleep notifications use systemd-logind and
network changes use NetworkManager and Qt reachability where available.

Set `auto_reconnect = false` in `[window]` to turn retries off. A tile's
own `auto_reconnect` setting overrides that default.

On native Wayland, Sheprdr asks the compositor to forward shortcuts such as
Super and Alt+Tab to the focused tile through
`zwp_keyboard_shortcuts_inhibit_manager_v1`. The footer shows **Shortcuts
remote** when the compositor confirms. Compositor policy can reserve keys.
On X11 or if the protocol is unavailable, system shortcuts stay local.

Click Connect, compare the SHA-256 fingerprint with the server and approve
it only if it matches. You can set `certificate_sha256` in the RDP profile.
The client asks for a password if the profile names a `username`. Omit it
for servers with their own login screen. Click New password to replace a
saved login. Each saved RDP password belongs to one host, port, certificate
and username. Enter the password again after changing the certificate or
upgrading from an earlier prototype that saved passwords without a fingerprint.
The client uses libsecret to save passwords, approvals and
Sunshine pairing keys in the system keyring. Leave secrets out of the
workspace file. Tests use an in-memory store and disposable loopback peers.

### Host tools

Set `ssh_target` to an OpenSSH alias or `user@host`. Verify the host key
and set up noninteractive login first. These actions require OpenSSH.

- Drag local files onto a connected desktop or choose **Host → Upload
  Files**. Check the destination and count before confirming. SFTP
  uses `upload_directory` (default `~/Downloads` below the session’s
  starting folder). The directory must exist. Use distinct filenames,
  including case. Links and directories are rejected. A private snapshot
  in your cache folder needs local space for the largest file. Renaming the completed upload
  may replace a file. Failed transfers can leave a hidden partial file.
- With `telemetry = true`, visible connected desktops check Linux CPU and
  memory and optionally the first NVIDIA GPU every ten seconds. Hover
  over Host for details.
- **Restart Remote Desktop Service** asks before restarting Linux xrdp
  with noninteractive sudo or the Sunshine user service. This may
  disconnect other people. Windows and GNOME services are unsupported.
- Set `wake_mac` to the adapter address for **Wake-on-LAN** on the local
  network. Wake uses UDP port 9 and works without SSH.

### Sunshine setup

For a Moonlight tile, use `kind = "moonlight"`, `codec = "h264"` and the
Sunshine app name, width, height and fps. Like the Mac app, Sheprdr uses
Sunshine's default discovery port. The `port`, `username` and
`certificate_sha256` fields apply only to RDP. Enter the displayed PIN on the
Sunshine host and check the fingerprint before approving. The client resumes
that app if it is already running and refuses to interrupt a different app.
If Sunshine forgets the client, click Pair again and repeat the PIN check.
This still requires the same server identity and certificate.
Sunshine uses the existing isolated Moonlight helper. The desktop decoder
uses FFmpeg directly and paints a Qt image per tile. No code was copied from
Moonlight Qt. The SDL window dependency was checked at version 6.2.0,
commit `de2467e433821664cdd2224aad8c89a625be1ad9`.

The tile header identifies the decoder that produced the picture. For H.264,
Sheprdr tries NVIDIA NVDEC and VA-API on accessible render devices. It falls
back to software if initialization, decoding or transfer to system memory
fails. Reconnecting tries hardware again. RDP uses the pinned FreeRDP
software graphics pipeline.

### Listen to a desktop

Each connection starts **Muted**. Click **Muted** to hear that desktop,
then **Sound** to mute it again. Several tiles can play at once. Hiding a
tile pauses playback and disconnecting clears the setting. This requires
a PulseAudio server or PipeWire with PulseAudio compatibility. The RDP
server must allow sound redirection. Linux uses manual speaker controls.

### Share a Linux microphone or camera

This experimental feature is in development after v0.3.4. It sends devices
on the computer running Sheprdr to an RDP desktop. Both inputs start off.

1. In **Mic & Camera**, enable the inputs you want for new RDP connections.
   Connect or reconnect the desktop. These choices last for this workspace
   session. Enabling a connection leaves both devices closed.
2. At the bottom of the tile, click **Mic · Off** or **Camera · Off**.
   Check the destination, choose a device and click **Share Microphone** or
   **Share Camera**. **Cancel** leaves any existing share in place.
3. Select the redirected device in the remote app. Windows must allow
   that kind of redirection. An xrdp desktop needs audio input redirection
   for the microphone and the [camera receiver](../docs/media-passthrough.md#receive-the-mac-camera-on-arch-linux)
   for video. Wait for **Sending** before opening Zoom there.
4. Click the active input to stop it or **Stop All** to stop both.
   Locking, switching users, sleeping, disconnecting, closing the workspace
   or choosing **View Only** stops affected shares. Share again explicitly
   after unlocking or reconnecting.

**Ready** means sharing is approved. **Waiting for desktop** means the
guest has yet to accept camera redirection. **Capturing** means an app on
the guest requested input. **Sending** means Sheprdr wrote a picture to
the connection. Any app on that desktop can request the shared input.
Focus, speaker mute and keyboard broadcast leave the destination unchanged.
Each input can go to one desktop at a time. To move it, click the input on
the other tile and confirm both names.

Microphones use PulseAudio or PipeWire with PulseAudio compatibility. Cameras
use V4L2 (the Linux video device interface) with MJPEG, JPEG or YUYV capture.
Virtual loopback cameras are excluded. Video encoding uses the CPU. Choose
**Low** for 360p at 15 fps, **Balanced** for 720p at 30 fps or **High** for
1080p at 30 fps. Headphones can help prevent echo.

Sharing stays off unless Sheprdr can verify an active, unlocked desktop with
systemd-logind (the Linux login service) and observe the screen lock.

- **Plasma and GNOME** use their desktop screen saver services.
- **Omarchy and other Hyprland desktops** need native Wayland. On
  [Omarchy 4.6.3](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-system-lock#L8),
  the shell locks the screen. Sheprdr listens directly to
  [Hyprland's lock events](https://github.com/hyprwm/Hyprland/blob/v0.57.2/src/protocols/LockNotify.cpp).
  You do not need to install hypridle. An XWayland launch cannot use these events.
- **Other desktops**, including Sway and niri, keep sharing off. A standalone
  screen saver can report “unlocked” without detecting a screen lock.

If a lock service disappears, restore it and reopen the workspace. After a
normal unlock, you can share again from the tile. Sharing never resumes on its own.

Checks so far used simulated lock events, generated video and a private
audio server. See the [Linux hardware checklist](../docs/media-passthrough.md#test-the-linux-sender).

### Certificate changes

A changed certificate blocks connection. After independently verifying a
planned certificate replacement, remove only the old approval in the
keyring. Look for the Sheprdr item whose account is `rdp/guest.example/3389`
or `sunshine/studio.example/47989`. Update any RDP fingerprint in the
workspace too. The next connection requires approval or pairing again.

### Watch a desktop

Choose **⋯** in the tile header or right-click its title. **View Only**
releases held keys and buttons and disables input and clipboard sharing
for that desktop until you turn it off. **Copy Screenshot** copies a
full-resolution PNG without the controls. The screenshot stays local
unless explicitly sent.

**Watchdog** can alert once on a screen change or after 30 seconds of
inactivity. The footer shows activity and lets you return to the alert.
Desktop notifications depend on system tray support. RDP tracks new
frames, while Sunshine samples the picture once a second. A blinking
cursor can count as activity and small or brief changes can be missed.

## Copy and paste

Click the guest picture. Press **Ctrl+Alt+V** to paste the local clipboard.
Use **Ctrl+Alt+P** for a terminal that expects Ctrl+Shift+V. You can copy
before selecting the tile. **Ctrl+V** still reaches the guest as a normal keystroke.

When accessing Linux through Moonlight, avoid Ctrl+Alt+Shift+V. The outer
Moonlight client can type its own computer’s clipboard before Sheprdr sees
the keys. Click outside the picture to release input if Moonlight intercepts
the release shortcut.

The **Clipboard** button sends the current copy to that tile without typing.
**Copied** means the RDP server requested the data or the Sunshine helper
confirmed the transfer. A guest application can still ignore the shortcut.
If RDP accepts an offer but never requests the data, try the terminal shortcut.
If the display changes focus while a paste is waiting, Sheprdr skips the keys.

RDP needs clipboard redirection on the server. It supports text and images
(PNG and uncompressed 24- or 32-bit DIB, including the standard 32-bit
color masks used by GTK, up to 8192 pixels per side, 16 megapixels and
64 MiB). When a browser supplies a PNG with one `http:`, `https:`, `data:`
or `blob:` address, RDP sends only the image. File selections and lists of
multiple addresses stay local. Sunshine shares text. Follow the
[guest helper instructions](../README.md#enable-sunshine-clipboard-sharing).
Existing owners and relays work unchanged. Set `ssh_target`, optionally
`clipboard_session`, and the guest's `session_type` (`wayland` by default
or `x11`) on the Moonlight tile. Verify SSH host keys and arrange noninteractive
sign-in first. Without an SSH target, the shortcut asks Sunshine to type the
text directly. Some guests ignore this and there is no delivery confirmation.

Set the following table outside `[[tiles]]` to change sharing.

```toml
[clipboard]
mode = "focused"
max_bytes = 1048576
```

| Mode | Automatic sharing |
| --- | --- |
| `focused` (default) | New copies travel between Linux and the selected guest. |
| `shared` | New copies reach all connected peers that support the format. |
| `mac_to_guest` | New Linux copies go to connected guests. Guest copies stay local. |
| `none` | Sharing, clipboard pushes and local paste shortcuts are off. |

The text limit is 1 to 1048576 UTF-8 bytes. File selections are skipped.
Sheprdr skips automatic copies marked private by password managers, including
the KDE password manager hint. Explicit paste and the button can send marked
text, so check the destination first. An unmarked item looks like any other copy.
Wayland compositors may restrict clipboard access while the app is in the
background. Use the explicit shortcut after selecting a desktop in that case.

### Broadcast input

Choose **Broadcast…** and tick at least two connected desktops visible
in the main window. Check the names and addresses before choosing
**Start Broadcast**. The red banner counts the recipients and a red
border marks each one. Every recipient gets your keystrokes and explicit
pastes, including passwords. The mouse stays on one desktop. Automatic
clipboard sharing pauses, and `none` still blocks paste.

Press **Esc** or click the banner to stop. Hiding or losing a recipient,
leaving the window, switching outside the group or suspending through
systemd-logind also stops the broadcast. The build needs Qt DBus.

## Tests and measurements

The desktop tests need the OpenSSL and FFmpeg commands, including libx264
encoding. To check the decoder separately with a synthetic red frame, run

```sh
ffmpeg -v error -f lavfi -i color=red:s=1280x720 -frames:v 1 -c:v libx264 \
  -tune zerolatency -f h264 -y desktop/build/red.h264
desktop/build/decoder_smoke desktop/build/red.h264
```

When the first picture is hardware decoded, the test forces a transfer error
on the second picture and requires software output for the next two pictures.
Append `'NVIDIA NVDEC'` to require an actual NVIDIA frame on the first pass.

The optional integration test uses a separate Sunshine process, two virtual
displays, a private network namespace with only loopback, a temporary home
and an in-memory credential store. It requires an Arch-style filesystem,
Bubblewrap, Xvfb, xdpyinfo, iproute2, Sunshine with X11 and software encoding,
and unprivileged user namespaces. From the repository root run
`desktop/tests/isolated.sh`. The test checks Moonlight input at the bridge
boundary. It has no access to the system input devices. A private command
substitutes the local relay for SSH inside Bubblewrap. It exercises the actual
guest clipboard on the second X display, including a paused guest during a
focus change. This leaves real SSH authentication for a manual check.

Run `desktop/tests/wayland.sh kwin` for a nested KDE test. This also needs
KWin, dbus-run-session, dbus-uuidgen, xwininfo and xdotool. The input driver
sends keys to the private Xvfb hosting KWin. Sheprdr runs as a native Wayland
client inside it. The test checks the keys received by FreeRDP and the
Moonlight bridge, repeated switches, and the local release shortcut.

For a Hyprland test, use a disposable virtual machine with only loopback,
a virtual display and a virtual keyboard. The tests also support a guest
fixture with a `/run/sheprdr-test` marker, no `/dev/uinput`, and a
`/run/sheprdr-test-keyboard` driver that sends the test's xdotool-style
key sequences through the hypervisor. Bind Alt+Tab in the guest to
`touch /tmp/keyboard-local`. Run `wayland_test` under Hyprland. It checks
that the binding fires only after keyboard release. With a private Xvfb
on `:72` running `pattern`, run `live_test bothTiles` there as a native
Wayland client as well. The VM and hypervisor driver are external test
fixtures. Never point these tests at an existing desktop session.

Run `desktop/tests/isolated.sh desktop/build measure` on Xvfb or
`desktop/tests/wayland.sh kwin desktop/build measure` under KWin to measure
RDP only, both tiles, then Sunshine only. Each stage warms up for two seconds and
samples five times for five seconds. The client counts new frames painted
in each Qt widget. CPU includes the Qt test process and its Moonlight helper.
One busy logical CPU counts as 100%. The servers, virtual displays and
compositor run in separate processes and are excluded. Both sources target 1280×720
at 30 fps. RDP changes a 64×64 patch. Sunshine streams a moving rectangle.

## Differences from the Mac app

- This client uses the Linux desktop keyring and normal window controls.
  Modifier keys and window switching follow the Linux desktop. On X11,
  system shortcuts stay local. Wayland shortcut forwarding depends on
  the compositor. The Mac menu bar and companion are Mac-only.
- Linux uses H.264 for Sunshine and keeps the configured RDP resolution
  when a tile grows. Per-tile audio is manual. The Mac's optional dynamic
  RDP resolution and audio-follow-focus controls are absent.
- Setup scans advertised services with Avahi. It skips address-range and
  Tailscale discovery. Connection Doctor checks the configured desktop
  service. Verify SSH access in your terminal.
- Saving Setup or Settings can close active connections after confirmation.
  Keeping settings in the same file preserves Mac-only options.
