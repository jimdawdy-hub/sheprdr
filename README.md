# Sheprdr

<img src="assets/icon/sheprdr-256.png" width="96" alt="Sheprdr icon: a shepherd's crook hooking a computer screen">

**See and use all your computers in one window.** Sheprdr shows the screens of your other computers side by side. Click one to use it, make it bigger, or give it its own window. It's free and runs on Macs, Arch Linux and Omarchy.

![Sheprdr on a Mac showing four remote desktops in a grid: three over RDP and one Omarchy desktop over Sunshine. Private names and addresses are blurred.](assets/screenshots/workspace.png)

The computers you connect to must share their screens in one of these ways:

- **RDP** (Remote Desktop) is built into Windows Pro and many Linux desktops.
- **Sunshine** is a free app that streams a screen smoothly. It's the server that Moonlight uses.

## Pick your version

| Your computer | Download | Then follow |
| --- | --- | --- |
| **Mac** with an Apple chip (M1 or later) | [`Sheprdr-v0.3.13-macOS-arm64.zip`](https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.13/Sheprdr-v0.3.13-macOS-arm64.zip) | [Mac steps](#install-on-the-mac) |
| **Mac** with an Intel processor | [`Sheprdr-v0.3.13-macOS-x86_64.zip`](https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.13/Sheprdr-v0.3.13-macOS-x86_64.zip) | [Mac steps](#install-on-the-mac) |
| **Omarchy** or **Arch Linux** | [`sheprdr-0.3.4-1-x86_64.pkg.tar.zst`](https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.4/sheprdr-0.3.4-1-x86_64.pkg.tar.zst) | [Linux steps](#install-on-arch-linux-or-omarchy) |
| Another kind of Linux | No ready-made download | [Build it yourself](desktop/README.md#build-and-run) |

**Which Mac do I have?** Open the Apple menu and choose **About This Mac**. If you see **Chip**, get the Apple version. If you see **Processor**, get the Intel version. Both need macOS 14 or later.

There is no Windows version, but you can connect to Windows computers. The [changelog](CHANGELOG.md) lists what's new.

**New in v0.3.13 for Mac.** Sound from Windows and other RDP desktops no longer stutters when it arrives unevenly or in bursts. The Linux app hasn't changed since v0.3.4.

**New in v0.3.4.** Share your Mac's [microphone](#try-the-microphone-on-a-mac) and [camera](#try-the-camera-on-a-mac) with an RDP desktop for a Zoom call. Both features are experimental and start off.

The Arch Linux package now includes an optional [camera receiver](docs/media-passthrough.md#receive-the-mac-camera-on-arch-linux). Enable it on the remote Linux desktop to use your Mac's camera there. The Linux app can't share the Linux computer's own camera or microphone yet.

## Install on the Mac

1. **Download** the ZIP file for your Mac from the table above.
2. **Check the download.** This makes sure your file is the same one published here. Download [`SHA256SUMS`](https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.13/SHA256SUMS) to the same folder. Then open the Terminal app and paste this:

   ```sh
   cd ~/Downloads
   shasum -a 256 --ignore-missing -c SHA256SUMS
   ```

   You should see the ZIP file's name followed by `OK`. If it says `FAILED`, delete the file and download it again. If your browser already unzipped it, turn that off or use another browser, because the check needs the ZIP file.
3. **Install it.** Quit Sheprdr if it's already open. Double-click the ZIP file, then drag **Sheprdr** into your **Applications** folder. If you're updating, choose **Replace**.
4. **Open it.** The first time, your Mac will say it can't check Sheprdr for malicious software. That's expected. Apple only checks apps from paid developer accounts, and this project doesn't have one. To allow it:
   1. Click **Done** or **Cancel** on the message. Don't move the app to the Trash.
   2. Open **System Settings → Privacy & Security** and scroll down to **Security**.
   3. Next to the message about Sheprdr, click **Open Anyway**. The button stays for about an hour after you try to open the app.
   4. Enter your Mac password and confirm.

You do step 4 once for each new version. If you saved passwords in Sheprdr, your Mac also asks for your login password after an update. Choose **Always Allow** so it doesn't ask again until the next one.

<details>
<summary>No Open Anyway button?</summary>

Do this only after the check in step 2 says `OK`. It removes the download mark from Sheprdr, so macOS skips its check for this app only.

```sh
xattr -dr com.apple.quarantine /Applications/Sheprdr.app
```

A Mac managed by a company or school can block both methods. Ask its administrator.

</details>

## Install on Arch Linux or Omarchy

1. **Download and check it.** Open a terminal and paste this. The last line makes sure your file is the same one published here.

   ```sh
   cd ~/Downloads
   curl -LO https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.4/sheprdr-0.3.4-1-x86_64.pkg.tar.zst
   curl -LO https://github.com/jimdawdy-hub/sheprdr/releases/download/v0.3.4/SHA256SUMS
   sha256sum --ignore-missing -c SHA256SUMS
   ```

   You should see the package's name followed by `OK`. If it says `FAILED`, delete the file and download it again.
2. **Install it.** Quit Sheprdr if it's already open, then run:

   ```sh
   sudo pacman -U ./sheprdr-0.3.4-1-x86_64.pkg.tar.zst
   ```

3. **Open it.** Choose **Sheprdr** from your app launcher.

**Did pacman say something is missing?** Update your whole system, then try again. Use `omarchy-update` on Omarchy or `sudo pacman -Syu` on Arch. Sheprdr needs Qt 6.12 and FFmpeg 9 from your system.

**To update Sheprdr,** download and install the newer package the same way. Pacman won't do it for you, because Sheprdr isn't in the Arch repositories or the AUR.

**To remove it,** run `sudo pacman -R sheprdr`. Your settings and saved passwords stay.

The package is for regular 64-bit Intel and AMD computers (x86-64). The [Linux guide](desktop/README.md) covers shortcuts, copy and paste, and [what differs from the Mac app](desktop/README.md#differences-from-the-mac-app).

## Connect your first computer

1. The setup window opens the first time you start Sheprdr. It's called **VM Setup** on a Mac and **Setup** on Linux.
2. Type the other computer's name or IP address, or click **Scan** to look for it.
3. Choose **RDP** or **Sunshine**, whichever that computer uses, and save.
4. Connect.
   - **RDP:** Sheprdr shows a long code called a fingerprint. It proves you reached the right computer. Compare it with the one on that computer before you trust it. Sign in with the user name and password you use there.
   - **Sunshine:** Sheprdr shows a PIN. Type it into Sunshine on the other computer.

Does the other computer still need setting up? See [Windows and Linux setup](#connect-to-a-windows-or-linux-desktop).

## Build the Mac app from source

You need an Intel or Apple Silicon Mac with macOS 14 or later, an Apple toolchain with Swift 6, Go 1.25 or later, Python 3.9 or later, Git, Make, CMake, pkg-config, OpenSSL 3 and Opus. Use Xcode or compatible Command Line Tools. The build detects Homebrew's `openssl@3` or uses `OPENSSL_ROOT_DIR` if set. Install `opus` with Homebrew to provide `libopus.a`, its pkg-config file and the license notice.

From the checkout containing the workspace changes, build and verify the bundle.

```sh
make native-deps
make test
make test-native
make package-mac
codesign --verify --deep --strict app/.build/Sheprdr.app
```

`make native-deps` builds the pinned FreeRDP and Moonlight dependencies. Rerun it when upgrading to pick up self-contained Windows sign-in support and the audio and display channels. `make package-mac` produces an ad-hoc-signed bundle at `app/.build/Sheprdr.app` for the type of Mac that builds it, with the Mac clipboard helper, a signed Moonlight helper and the runtime libraries.

**About Sheprdr** shows the version and build number. For downloads from the [Mac workflow](https://github.com/jimdawdy-hub/sheprdr/actions/workflows/mac.yml), the number in parentheses identifies the run. Run 117 is 0.3.1 (117), run 118 is 0.3.2 (118), and so on. Intel and Apple Silicon share a number. Retrying a run keeps it. Local builds count separately from the previous app in the same output directory. Removing that app resets the local count.

## Configure and launch

On first launch, **VM Setup** opens with an empty workspace. Enter a hostname or IP address, or select a local network or Tailscale network and click **Scan**. Select a scan result to fill in the address and service. Sheprdr suggests a MagicDNS or local mDNS name when available and keeps the detected address for the connection.

If you enter an address by hand, choose **RDP (Windows, GNOME, xrdp)** or **Sunshine**. **Test Connection** checks the selected service. The guest can still require a login or pairing PIN. You can save an offline profile.

The first save creates `~/.config/sheprdr/config.toml`. For manual setup, copy the [portable starter](app/Sheprdr/Config/starter.toml) to that path and edit it. The [example configuration](config.example.toml) shows named RDP and Sunshine profiles, clipboard settings, and agent mappings. If you skip Setup, use **Add VM** or **Settings** in the sidebar at any time.

For Sunshine, enter the displayed PIN on the server during first pairing. The Mac app stops before launching or resuming a stream if the server reports an unknown state. For RDP, choose **Save in Keychain** at sign-in to reuse a password.

You can connect several Sunshine desktops at once. Each tile runs a separate signed Moonlight helper over a private local socket. Disconnecting one tile leaves the others running. The number of smooth streams depends on the Mac's video decoder, network capacity and the selected resolutions and frame rates.

In a local test, two independent Sunshine servers each streamed a 1280×800 desktop with 60 fps requested. Keyboard input changed only the selected desktop. The second stream kept responding after the first disconnected. This short test used synthetic screens and software encoding.

Check an existing configuration with the bundled executable.

```sh
app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --check-config "$HOME/.config/sheprdr/config.toml"
```

To try a separate file, run `app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --native /path/to/config.toml` from the checkout.

## Connect to a Windows or Linux desktop

In **VM Setup**, choose **RDP** and enter the host and port shown by the computer you want to control. You can also paste `desktop.example:3390` or `[2001:db8::1]:3390` into Quick Add or Address. This works the same way for a physical computer and a VM. No SSH account or Cotal setup is required.

| Host | What to enter |
| --- | --- |
| [Windows Remote Desktop](https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/remotepc/remote-desktop-allow-access) | Enable Remote Desktop on Windows Pro, Enterprise, Education or Server and allow the account to connect. Keep Network Level Authentication enabled. Use the account password and a user name such as `DOMAIN\alex` or `alex@example.org`. Windows Home cannot host a built-in RDP session. |
| [GNOME Desktop Sharing](https://help.gnome.org/gnome-help/sharing-desktop.html) | Use the Login Details and port under Remote Desktop in GNOME Settings. Enable remote control to type and click. With [Remote Login](https://help.gnome.org/gnome-help/remote-login.html) also enabled, Remote Login uses 3389 and Desktop Sharing can move to another port such as 3390. |
| [KDE Plasma](https://github.com/KDE/krdp) | Enable Remote Desktop in System Settings and use the account and port configured for that service. Use KRdp 6.4 or later with FreeRDP 3. |
| [xrdp](https://www.xrdp.org/) on Linux | Use the RDP port and Linux login. If your server presents a graphical sign-in screen, you can leave the password blank in Sheprdr and sign in there. |

When prompted, compare the full SHA-256 fingerprint with a trusted copy from the host before choosing **Trust & Connect**. GNOME shows it under **Verify Encryption**. Sheprdr saves the fingerprint for that profile and blocks a changed certificate. After verifying a replacement independently, use **Forget Certificate** in VM Setup, save and reconnect.

**v0.2.0 and later.** Password sign-ins require first-use approval even if the certificate has a trusted issuer. If you select Keychain saving in VM Setup or at sign-in, Sheprdr keeps the password in memory until you approve the certificate. A saved password only works for the same host, port, user and certificate. Enter it again after upgrading from v0.1.0 or replacing a certificate. Sheprdr leaves older entries in Keychain. You can remove obsolete `org.sheprdr.rdp` entries in Keychain Access after checking the account name.

If you need to correct a password while the tile is waiting for approval, choose **Edit Profile** on the tile to open VM Setup. Enter the new password for the same account, choose whether to **Save password in Keychain** and click **Save Profile**. After you verify the fingerprint, **Trust & Connect** uses the new password and your latest save choice.

After a rejected login, choose **Sign In…** on the tile to try another password. To update a saved password, choose **Edit Profile**, enter the new password, check **Save password in Keychain** and click **Save Profile**. Choose **Reconnect** when you’re ready to try again.

The native client supports TLS and NLA. The bundled build omits Kerberos. On disposable Debian VMs, the native client connected to xrdp, GNOME Remote Desktop 48.1 and KDE KRdp 6.7.4. All three accepted keyboard input and produced full-size screenshots. The xrdp tests also covered live resizing and two-way clipboard text.

Local FreeRDP peers exercised NLA with both plain and domain-qualified user names. A Windows host and GNOME’s handoff from Remote Login to a user session still need separate checks.

**KDE shows video but typing has no effect.** In a Debian VM with KRdp 6.3.5 and FreeRDP 3.15, the server interpreted key presses as releases. Update the host to a version with [KDE’s FreeRDP 3 keyboard fix](https://github.com/KDE/krdp/commit/0fcf4e51e4683d9253ad226c3d8b663651cec9e0), included in [KRdp 6.4](https://github.com/KDE/krdp/blob/v6.4.0/src/InputHandler.cpp#L186), or use xrdp.

## Use the workspace

Select **Connect** on a tile or next to an offline host in the sidebar. Click the guest picture or **Focus** to send input to that desktop. The accent border marks the active desktop. **Return to Mac** minimizes Sheprdr and releases guest input. Restore the window and click a desktop to resume typing.

### Organize hosts and workspaces

- Double-click a tile title to rename it. Drag the title onto another tile to change the saved order. Connected desktops appear first, followed by connecting and offline desktops.
- Click **Offline** below the grid to collapse or expand offline tiles. **Remove** disconnects a desktop and keeps it hidden across launches. Use **Add Back** under **Hosts** to restore the tile. The profile stays in **Settings → VM Setup**.
- Click **+** beside **Workspaces** to save the current group and its order. The group includes collapsed offline tiles. Reuse a name to replace the group.
- Opening a saved workspace disconnects and hides desktops outside the group. **All Hosts** restores every tile. Right-click a workspace and choose **Delete Workspace** to delete only the group.

Sheprdr saves the order and hidden tiles under `[navigator]` and named groups under `[workspaces]` in `config.toml`.

### Switch desktops and layouts

Choose a layout in the toolbar or the **View** menu. The menu also offers full screen.

| Shortcut | Action |
| --- | --- |
| **⌃⌘G** | **Grid** shows equal-sized tiles. |
| **⌃⌘H** | **Hero + Filmstrip** enlarges one desktop. Scroll the thumbnail row and click another desktop to enlarge it. |
| **⌃⌘S** | **2-Up Split** shows two desktops side by side. Right-click each tile header and choose **Pin for Split** to keep a specific pair. |
| **⌃⌘P** | **Pop Out / Snap Back** moves the selected tile into a resizable window. Close the window to return the tile. |
| **⌘1** through **⌘9** | Focus a desktop by position, with connected desktops first. In **Hero + Filmstrip**, the selected desktop becomes the large view. |
| **⌘K** | Open the **Command Palette**. Type part of a desktop name or command. Use the arrow keys to select, Return to run, or Escape to close. |
| **⌃⌥⇧Z** | Toggle **Overview / Zoom**. |
| **⌃⌥⇧M** | **Return to Mac**. |
| **⌃⌥⇧Q** | Disconnect the focused Moonlight stream. |

Use **Settings → Keybindings** to change the default zoom and Return to Mac shortcuts. Turn off numbered shortcuts there if the guest needs **⌘1** through **⌘9**.

**⌘,** opens Settings, **⌃⌘F** toggles full screen, and **⌘Q** quits Sheprdr. These shortcuts stay on the Mac during guest input and broadcast. A custom Zoom or Return to Mac binding takes precedence.

**Zoom**, **Hero** and pop-out windows scale the desktop’s configured size to fit. On servers with RDP Display Control, they can request the view’s pixel dimensions instead. That suits large monitors but makes text small on a laptop. To turn it on, select **Fit resolution to zoom, Hero and pop-out windows** in VM Setup or set `dynamic_resolution = true` on the RDP tile. Reconnect to apply the change.

### Listen to desktop audio

New connections start muted. Click a speaker in a tile header to listen to that desktop. You can listen to several desktops at once. Hiding a desktop pauses its audio, and disconnecting clears the speaker setting.

Choose **View → Audio Follows Focus** to hear only the desktop receiving keyboard input. Moving focus switches audio, and leaving the workspace silences it. This preference is saved as `follow_focus_audio` in `[window]`. The RDP server must allow audio redirection.

### Try the microphone on a Mac

Microphone sharing is experimental and starts off. In **Settings → Audio & Video**, choose an input and click **Test Microphone** to check its level locally. Leave the tab to end the test.

1. Enable microphone sharing for new RDP connections. Connect or reconnect the Windows desktop. The server must allow audio recording redirection.
2. Click the microphone beside that desktop’s speaker. Check the named input and destination before approving. Allow microphone access on the Mac if prompted.
3. Choose the redirected input in the remote recording app. **Ready** means you have granted access. **Capturing** means the guest has opened the microphone.
4. Click **Stop All** in the banner or click the same microphone again to revoke access. Locking the Mac, switching users or sleeping also stops sharing. Unlocking, waking, reconnecting or answering an old permission prompt never starts it again.

Switching desktops and muting speakers keep the original destination by default. To use a different input for one desktop, choose **More → Select Microphone** on its tile. If the Mac's output changes, share again to use the new output for echo cancellation. During capture, **Connection Doctor** shows callback sizes and audio drops. See the [Mac microphone test checklist](docs/media-passthrough.md#test-the-mac-microphone) for hardware checks and troubleshooting.

### Try the camera on a Mac

Camera sharing is experimental and starts off. Windows requires RDP camera redirection. An Arch Linux desktop running xrdp needs the [optional camera receiver](docs/media-passthrough.md#receive-the-mac-camera-on-arch-linux).

1. In **Settings → Audio & Video**, select a camera and quality. **Preview Camera** shows local video only. Leave the tab to stop previewing.
2. Enable camera sharing for new RDP connections. Connect or reconnect the desktop. On Linux, set up the receiver once so it starts with the remote desktop.
3. Click the camera button on the desktop tile. Check the device and destination and approve access. On Linux, wait for **Sending** before opening Zoom. Select **Sheprdr Camera** in the remote app. On Windows, the name may end in **(redirected)**.
4. Click the camera again to stop video or **Stop All** to stop both camera and microphone. Locking the Mac, switching users or sleeping stops both too. Closing Zoom alone leaves the Linux receiver streaming.

**Waiting for desktop support** means the remote desktop hasn't negotiated the camera channel. **Ready** means Sheprdr announced the camera. **Capturing** means the desktop opened a stream. **Sending** means Sheprdr wrote at least one picture to that stream. If Zoom shows no picture, open **More → Connection Doctor** for the latest request status and frame counts.

Use **More → Select Camera** for a desktop-specific camera or quality. Remote video requires hardware H.264 encoding on the Mac.

Sharing has shown live video from an Intel Mac in Windows Camera and Zoom on Windows 11, and in Zoom on Arch Linux over xrdp. Nobody has tried it from an Apple Silicon Mac yet. See the [camera test checklist](docs/media-passthrough.md#test-the-mac-camera) for the remaining hardware checks.

### Broadcast to selected desktops

Open **Broadcast Mode** from **View** or **⌘K**. Check the names and addresses of at least two connected desktops visible in the main window, then click **Start Broadcast**. The red banner shows the count. Each recipient has a red border.

Every checked desktop receives keystrokes and explicit pastes, including passwords. Mouse input stays on one desktop. Automatic clipboard sharing pauses during broadcast. **None** still blocks pasting from the Mac.

Press **Esc** or click the banner to stop. Changing focus to another desktop outside the group, losing a recipient, hiding a selected tile, minimizing the window, switching apps or putting the Mac to sleep also stops broadcasting.

### Watch or copy a desktop

Use **Copy Screenshot** from a connected tile’s menu, or select the desktop and use **⌘K**. Sheprdr copies a full-resolution PNG without the window frame or controls. On older macOS versions a Sunshine screenshot can take a few seconds while the next complete frame arrives.

The footer shows **Active** or the time since the last visual change. Choose **Watchdog → Notify when idle (30s)** or **Notify on screen change**. Allow notifications on the Mac. Each alert fires once, and clicking it focuses the same connection. You can also use the palette to set an alert or **Toggle Watchdog** to switch between idle monitoring and off.

Visual activity measures changes to the screen, so it can include a blinking cursor or miss a small update. RDP uses framebuffer damage. On macOS 14.4 and later, visible Sunshine tiles compare samples of the displayed picture. Hidden tiles and earlier systems use the timing information available in the stream.

### Check a failed connection

Click the stethoscope on a failed tile to open **Connection Doctor**. It checks ping, the configured RDP port (default 3389), Sunshine port 47989, and SSH port 22. It also reports the Tailscale path when available. A firewall can block ping while the service still answers. Choose **Retry** or **Edit Profile**. If a saved RDP certificate changed, verify the replacement before choosing **Forget Certificate**.

**View → Auto-Reconnect** is on by default. Override it per desktop in VM Setup. After a network failure, eligible desktops retry after 2, 4, 8, 16 and then 30 seconds. **Cancel** stops retries. A one-use password requires manual sign-in. Authentication and certificate errors stop automatic attempts.

After wake or a network change, Sheprdr probes previously active, eligible desktops before reconnecting. To start over manually, choose **Reconnect All** in **View** or **⌘K**. This includes offline hosts in the workspace and can prompt for credentials.

### Transfer files and check a host

In **VM Setup**, enter an **SSH target** such as `user@host` or an alias from your Mac’s SSH configuration. Use **Open SSH in Terminal** in the tile menu to verify the host and sign in. Background commands require a trusted host key and noninteractive authentication.

- **Upload files** by dragging regular files from Finder onto a connected desktop. Confirm the SSH destination and file count. The host must support SFTP and the upload folder must already exist. The default `~/Downloads` means the Downloads folder under the SFTP session’s starting directory. Set `upload_directory` to use another folder. Progress counts completed files.
- **Show Linux CPU, RAM and GPU usage over SSH** enables `telemetry` for that desktop. While the tile is visible, one command samples Linux CPU and memory every ten seconds and reads the first NVIDIA GPU when `nvidia-smi` is available. Hover over the badge, or over the title on narrow tiles, for details.
- **Restart Remote Desktop Service** asks for confirmation before restarting Linux xrdp via noninteractive sudo or the Sunshine user service. Restarting a service can disconnect other users. This action does not manage Windows or GNOME services.
- **Wake-on-LAN** sends a local network wake packet to the configured `wake_mac` address. It requires a compatible adapter on the local network and works without SSH.

Give each file in a drop a distinct name. Sheprdr rejects matching filenames, including names that differ only in capitalization, before starting the transfer.

Sheprdr checks each file’s identity before and after confirmation and sends a private local copy. Allow free space for the largest file. Finish editing files before dropping them. The same file can still change in place before its copy starts.

Each upload uses a hidden `.sheprdr-<id>.part` file in the destination folder. Sheprdr renames it only after the transfer finishes. Replacing an existing file requires a server that supports overwriting by rename. Sheprdr requests owner-only permissions for the new file, so a replacement can change who has access. An interruption or failed rename can leave the hidden file behind.

If you change the desktop address, protocol, RDP port, user or Sunshine app while connected, reconnect the tile to resume input and clipboard sharing. Renaming the tile leaves the connection and any uploads running.

### Enable Cotal

Cotal (https://github.com/Cotal-AI/Cotal) is a mesh network for AI agents that allows instant messaging between agents.  An agent on 1 VM (Eg. Mac-Codex) can instantly request an agent on another VM (Eg. Omarchy-Claude) to review code, take actions (if previously authorized by the user) and assist in any task.  It is a powerful system with a number of features.

The `[cotal]` section is optional. Existing configurations without `enabled = true` keep the watcher off and hide the mesh and agent status.

In **Settings → Integrations**, select **Enable Cotal**. Check the executable path and space, then click **Save Integrations**.

Right-click a tile header and choose **Assign Agent to Tile**. Sheprdr saves exact agent names under `[cotal.agent_tiles]` and shows their status on the assigned tile. Select a mapped agent in the sidebar to focus its desktop. Unmapped `mac-*` agents and Spark appear under the Mac. Other unmatched names appear under **Unassigned**.

Click the **Cotal Mesh** health badge to open **Mesh Inspector**. The inspector shows the space and last snapshot time. It explains warnings, gaps in updates, and malformed or oversized records. **Restart Watch** restarts the observer without disconnecting desktops.

### Paste from the Mac

Open **Settings → Clipboard** or **Help → Clipboard Help** for sharing options and paste shortcuts. Choose a mode and click **Save Clipboard** to apply it to connected desktops. The `mode` field in `[clipboard]` accepts all four v.0.0.2 settings. Existing choices survive profile edits.

| Mode | What moves |
| --- | --- |
| `focused` | New copies move between the Mac and the focused desktop. This is the default for new profiles. |
| `shared` | New copies reach every connected clipboard peer. Only choose this when all desktops may receive the same content. |
| `mac_to_guest` | New Mac copies reach every connected peer. Guest copies stay on the guest. |
| `none` | Sheprdr stops automatic sharing, manual clipboard pushes and Mac-to-guest paste. Guest-local copy and paste still work. |

Copy plain text, click the connected desktop or its **Focus** button, then press **Command–V** or choose **Edit → Paste**. You can copy before selecting the desktop. This works with the default profile and requires no SSH setup. In an RDP terminal that uses Control–Shift–V, press **Command–Shift–V**. Use the guest’s own paste shortcut to paste its existing clipboard.

Sheprdr skips file URLs and Mac clipboard items marked concealed or transient during automatic sharing on both protocols. An explicit paste or clipboard push can still send marked text. Only use it on a trusted desktop.

If the Mac clipboard changes before the Sunshine helper handles a push, the push fails. Copy the intended text and click the clipboard icon again. Sheprdr ignores an identical reply from the destination to keep a targeted paste from spreading to other desktops. A deliberate repeat of the same text can also be ignored until you copy something different.

Enable clipboard redirection on the RDP server for two-way text and image copies. The Mac uses PNG or TIFF. RDP uses PNG or uncompressed 24-bit or 32-bit Windows bitmaps. Images are limited to 8,192 pixels per side, 16 megapixels and 64 MiB per transfer. The workspace byte limit applies to text.

Without the SSH helper below, **Command–V** asks Sunshine to type the text, which some Linux desktops ignore. With the helper connected, Sheprdr puts the text on the guest clipboard, waits for the guest to confirm it, then presses **Shift–Insert**. Some terminals use **Shift–Insert** for highlighted text instead of the clipboard. In those, use **Command–Shift–V**, which presses **Control–Shift–V**. The helper also shares text automatically in both directions.
After changing the SSH target, clipboard login or display system, reconnect before sharing the clipboard with that destination.

### Enable Sunshine clipboard sharing

Build the helper on a compatible Linux amd64 system with Go, a C compiler, pkg-config, and X11, XFixes, and Wayland client development files. Install it under the SSH user's home directory on each participating guest.

```sh
make package-linux
install -Dm755 cliphub/bin/cliphub-linux "$HOME/.local/bin/cliphub-linux"
```

In a terminal **inside the graphical login you want to share**, note `XDG_SESSION_ID`, then run the owner. Keep the owner running while sharing. Use `x11` for an X11 login and `wayland` for a Wayland login. The Wayland owner requires `ext-data-control-v1` and one seat.

```sh
printf '%s\n' "$XDG_SESSION_ID"
~/.local/bin/cliphub-linux owner x11
# In the Wayland login, run ~/.local/bin/cliphub-linux owner wayland instead.
```

Set that tile's `clipboard_session` to the login ID and its `ssh_target` to the host or SSH alias configured on the Mac. The app uses the Mac's SSH identities and known-host verification. If you omit the login ID, the relay requires exactly one matching live owner.

- To send text copied before you selected the guest, click the clipboard icon in the tile header. The tile shows **Copied to** and its name once the text arrives. The icon does not paste, so use the guest’s paste shortcut next.
- Clipboard transfers support UTF-8 plain text up to the configured `max_bytes` limit of at most 1 MiB.

## Known issues and limits

For Linux, see [the Linux guide](desktop/README.md) for [clipboard sharing](desktop/README.md#copy-and-paste), host tools and platform differences. The Linux app was used by hand on Omarchy with RDP and Sunshine desktops. Broadcast, screenshots, host tools and the Cotal roster have automated tests but have not been used by hand on Linux.

- v0.2.0 was used on an Intel Mac and an M1 MacBook Air, both with macOS 14. Automated tests run on macOS 15 on both types of Mac. Sound, reconnecting after sleep and saved passwords have not been checked on Apple Silicon. Recovery tests use simulated sleep and route changes. Hardware sleep, roaming and server compatibility still need live validation.
- macOS may ask for your Mac login password before Sheprdr reads a saved RDP password or Sunshine identity. **Allow** covers one read. **Always Allow** covers that entry for the installed build. Builds are ad-hoc signed, so macOS asks again after you install a new one. If a Sunshine stream times out while the prompt is open, approve it in the foreground and reconnect.
- Camera sharing has been used by hand from one Intel Mac only. On another Mac, the Windows Camera app may show no picture even if Zoom works, because its fix recognizes only the video headers from that Intel encoder. If that happens, check the frame counts in **Connection Doctor** and [open an issue](https://github.com/jimdawdy-hub/sheprdr/issues).
- Microphone sharing passed hands-on checks from one Intel Mac to an Arch Linux desktop, including a Zoom self test. No check with a Windows desktop or from an Apple Silicon Mac is recorded yet.
- Once enabled, the Linux camera receiver should start when you log in to the remote desktop. Startup after a fresh login is still untested.
- Sunshine clipboard sharing needs a running owner in the intended guest login. A missing owner, ambiguous login, or untrusted SSH host makes sharing unavailable for that destination while video can continue.
- Black bars encoded by Sunshine are inside the video rectangle and can receive pointer input. The margins Sheprdr adds outside the fitted image ignore clicks.
- The optional Thincast companion can miss the first keystroke after an xrdp desktop reconnects. Click inside the guest terminal first when using that companion. The native xrdp route passed the reconnect check. [Companion findings](https://github.com/jimdawdy-hub/sheprdr/pull/1#issuecomment-7254012154)
- The native and stock benchmarks used different window sizes. The runs record CPU and frame behavior under those conditions. [Benchmark results](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7265123596)

## Test and troubleshoot

Run `make test` for the shared tests and `make test-native` on a Mac for the native bridge and app suites. For a disposable Wayland test compositor, set `SHEPRDR_WAYLAND_TEST_DISPLAY` to its absolute socket path under `/tmp` and have `wl-copy` and `wl-paste` available.

Run the native suite in an unlocked graphical session so macOS can enter and leave full screen. On the Intel test Mac, standalone Command Line Tools required a SwiftPM overlay for Swift Testing. The [build record](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7264869281) shows that setup and the verification commands. [Original implementation handoff and test plan](https://github.com/jimdawdy-hub/sheprdr/blob/v0.1.0/ARCHITECTURE.md)

Set `SHEPRDR_FRAME_STATS=1` before launching from a terminal to emit opt-in JSON frame samples to stderr. Use counter differences within the same connection generation and Moonlight renderer epoch. RDP reports drawn and coalesced framebuffer revisions. Moonlight reports submissions and sequence gaps, plus AVFoundation presentation and drop counters on macOS 14.4 or later.

The optional companion can select existing Thincast and Moonlight windows. Run `make companion-trial`, grant the needed macOS Accessibility access, then use `app/.build/companion/SheprdrCompanion --list-windows` to set each `window_title` in the configuration. [Companion acceptance](https://github.com/jimdawdy-hub/sheprdr/pull/2#issuecomment-7259689679)

## License

The new Linux client in `desktop/` uses [GPLv3](desktop/LICENSE).

Sheprdr's original source is available under the [MIT License](LICENSE). Third-party dependencies and generated Wayland protocol files retain their own licenses and notices. The Mac bundle ships the application and dependency notices in `Contents/Resources/Licenses`, including the [GPLv3 license for the pinned Moonlight common library](https://github.com/moonlight-stream/moonlight-common-c/blob/f900dd4767759c7b9d0e93bcea666b55c69ea62f/LICENSE.txt).

The [release](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v0.3.13) includes `Sheprdr-0.3.13-source.tar.gz` with application and dependency sources. See `SOURCES.txt` in the archive for revisions, checksums and the OpenSSL 3.5.10 build settings.
