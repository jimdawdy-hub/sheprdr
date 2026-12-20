# Sheprdr

Sheprdr puts your RDP and Sunshine desktops in one Intel Mac window alongside your Cotal roster. You can zoom a desktop, send it keyboard and pointer input, and share text with its clipboard. One Sunshine desktop can stream at a time.

**[v.0.0.2](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v.0.0.2)** is an Intel Mac source prerelease. It pauses rendering for hidden desktops and adds clipboard controls. See the [changelog](CHANGELOG.md) for changes since the first alpha.

## Install on the Mac

You need an Intel Mac with macOS 14 or later, an Apple toolchain with Swift 6, Go 1.25 or later, Python 3.9 or later, Git, Make, CMake, pkg-config, and OpenSSL 3. Use Xcode or compatible Command Line Tools. The build detects Homebrew's `openssl@3` or uses `OPENSSL_ROOT_DIR` if set.

From the checkout containing the workspace changes, build and verify the bundle.

```sh
make native-deps
make test-native
make package-mac
codesign --verify --deep --strict app/.build/Sheprdr.app
```

`make native-deps` builds the pinned FreeRDP and Moonlight dependencies. `make package-mac` produces the ad-hoc-signed Intel bundle at `app/.build/Sheprdr.app` with the Mac clipboard helper and runtime libraries.

### Configure and launch

On first launch, **VM Setup** opens with an empty workspace and portable defaults. Enter an IP address or hostname manually, or choose a local network or your tailnet (your Tailscale network) and click **Scan**. Choose the detected address and service, name the desktop, and select RDP/xrdp or Sunshine. **Test Connection** reports the stages it can verify. The guest can still require a login or pairing PIN. You can save an offline profile.

The first save creates `~/.config/sheprdr/config.toml`. For manual setup, copy the [portable starter](app/Sheprdr/Config/starter.toml) to that path and edit it. The [example configuration](config.example.toml) shows named RDP and Sunshine profiles, clipboard settings, and agent mappings. If you skip Setup, use **Add VM** or **Settings** in the sidebar at any time.

On the first connection to a self-signed RDP desktop, click **Trust & Connect** if you recognize the address. Sheprdr remembers its certificate in the profile and reconnects automatically. If that certificate changes, Sheprdr blocks the connection. After confirming the guest was reinstalled or its certificate was replaced, use **Forget Certificate** in VM Setup, save, and reconnect. RDP passwords can be saved in macOS Keychain. Sunshine uses PIN pairing.

To validate an existing file, run:

```sh
app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --check-config "$HOME/.config/sheprdr/config.toml"
```

To try a separate file, run `app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --native /path/to/config.toml` from the checkout.

## Use the workspace

- Select **Connect** on a remote tile. For xrdp, enter the guest credentials and use **Save in Keychain** if you want the app to reuse them. For Sunshine, approve the displayed PIN on the server during first pairing. Subsequent connections use the saved identity.
- Click the guest picture, its **Focus** button, or a mapped Cotal card to send input to that desktop. Roster cards show the last known state during an observer outage and refresh after reconnection.
- **Remove** disconnects a viewer and frees its tile for this run. **Add Back** restores it. All saved profiles appear at the next launch.
- **Return to Mac** minimizes Sheprdr and releases guest input. Restore the window to see the same live sessions. Click a guest or **Focus** to resume typing.
- Hidden desktops stay connected. Sheprdr pauses drawing when a tile is out of view or the window is minimized or fully covered. When you return, RDP shows its latest image and Moonlight requests a fresh keyframe.
- **View** offers fullscreen and overview/zoom. **Settings → Keybindings** edits the zoom and Return to Mac shortcuts. The defaults are **Control–Option–Shift–Z** and **Control–Option–Shift–M**. **Shift–Control–Option–Q** detaches a focused Moonlight stream.
- The sidebar shows mesh health independently of agent activity. Explicit agent mappings take precedence. Unmapped `mac-*` agents and Spark appear in **Mac Workspace**. Other unmatched names appear in **Unassigned**.

### Paste from the Mac

Open **Settings → Clipboard** to change modes. The change applies immediately and is saved for the next launch.

- **Shared** (default for new workspaces) shares new plain text between the Mac and all guests with connected clipboard helpers. To copy between guests, copy in the first, focus the second and use its native paste shortcut.
- **Mac → Guest** sends new Mac copies to all connected helpers. Copies made inside a guest stay there.
- **None (disabled)** stops automatic sharing and pasting Mac text into guests. Local copy and paste still work within each desktop.

Copy plain text, click the connected desktop or its **Focus** button, then press **Command–V** or choose **Edit → Paste**. You can copy before selecting the desktop. This works with the default profile and requires no SSH setup. In an RDP terminal that uses Control–Shift–V, press **Command–Shift–V**. Use the guest’s own paste shortcut to paste its existing clipboard.

Most Linux and Windows apps use **Ctrl–C / Ctrl–V**. Many Linux terminals use **Ctrl–Shift–C / Ctrl–Shift–V**. See **Help → Clipboard Help** for shortcut examples and guest setup.

RDP uses its clipboard channel for this action and needs clipboard redirection enabled on the server. Sunshine receives the text through Moonlight’s text input. The workspace clipboard byte limit applies to both.

### Enable automatic or two-way clipboard sharing

Build the helper on a compatible Linux amd64 system with Go, a C compiler, pkg-config, and X11, XFixes, and Wayland client development files. Install it under the SSH user's home directory on each participating guest.

```sh
make package-linux
install -Dm755 cliphub/bin/cliphub-linux "$HOME/.local/bin/cliphub-linux"
```

In a terminal **inside the graphical login you want to share**, note `XDG_SESSION_ID`, then run the owner. Keep the owner running while sharing. Use `x11` in a KDE xrdp login and `wayland` in the Omarchy login. The Wayland owner requires `ext-data-control-v1` and one seat.

```sh
printf '%s\n' "$XDG_SESSION_ID"
~/.local/bin/cliphub-linux owner x11
# In the Wayland login, run ~/.local/bin/cliphub-linux owner wayland instead.
```

Set that tile's `clipboard_session` to the login ID and its `ssh_target` to the host or SSH alias configured on the Mac. The app uses the Mac's SSH identities and known-host verification. If you omit the login ID, the relay requires exactly one matching live owner.

- Existing profiles with `mode = "focused"` keep sharing only between the Mac and the focused guest until you select a mode in Settings.
- **Send current Mac text** sends a copy made before selecting the guest.
- The three Settings choices are stored as `shared`, `mac_to_guest`, and `none` under `[clipboard]`.
- Clipboard transfers support UTF-8 plain text up to the configured `max_bytes` limit of at most 1 MiB.

## Known issues and limits

- This alpha targets Intel macOS. The acceptance run covered macOS 14.8.7. Sleep and wake remain untested.
- A saved Sunshine identity may prompt for Keychain access. If the stream times out while the prompt is open, approve it in the foreground and reconnect.
- Automatic or two-way clipboard sharing needs a running owner in the intended guest login. A missing owner, ambiguous login, or untrusted SSH host makes sharing unavailable for that destination while video can continue.
- One Moonlight stream can run at a time. Black bars encoded by Sunshine are inside the video rectangle and can receive pointer input. The margins Sheprdr adds outside the fitted image ignore clicks.
- The optional Thincast companion can miss the first keystroke after VM100 reconnects. Click inside the guest terminal first when using that companion. The native xrdp route passed the reconnect check. [Companion findings](https://github.com/jimdawdy-hub/sheprdr/pull/1#issuecomment-7254012154)
- The native and stock benchmarks used different window sizes. The runs record CPU and frame behavior under those conditions. [Benchmark results](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7265123596)

## Test and troubleshoot

Run `make test` for the shared tests and `make test-native` on the Intel Mac for the native bridge and app suites. For a disposable Wayland test compositor, set `SHEPRDR_WAYLAND_TEST_DISPLAY` to its absolute socket path under `/tmp` and have `wl-copy` and `wl-paste` available.

On the Intel test Mac, standalone Command Line Tools required a SwiftPM overlay for Swift Testing. The [build record](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7264869281) shows that setup and the verification commands. [Architecture and test plan](ARCHITECTURE.md)

Set `SHEPRDR_FRAME_STATS=1` before launching from a terminal to emit opt-in JSON frame samples to stderr. Use counter differences within the same connection generation and Moonlight renderer epoch. RDP reports drawn and coalesced framebuffer revisions. Moonlight reports submissions and sequence gaps, plus AVFoundation presentation and drop counters on macOS 14.4 or later.

The optional companion can select existing Thincast and Moonlight windows. Run `make companion-trial`, grant the needed macOS Accessibility access, then use `app/.build/companion/SheprdrCompanion --list-windows` to set each `window_title` in the configuration. [Companion acceptance](https://github.com/jimdawdy-hub/sheprdr/pull/2#issuecomment-7259689679)

## License

Sheprdr's original source is available under the [MIT License](LICENSE). Third-party dependencies and generated Wayland protocol files retain their own licenses and notices. The Mac bundle ships dependency notices, including the [GPLv3 license for the pinned Moonlight common library](https://github.com/moonlight-stream/moonlight-common-c/blob/f900dd4767759c7b9d0e93bcea666b55c69ea62f/LICENSE.txt).
