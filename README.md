# Sheprdr

Sheprdr is an Intel Mac workspace for two xrdp desktops, one Sunshine desktop, and your Cotal roster. It puts the desktops in one window with local zoom, keyboard and pointer routing, and optional session-bound text clipboard sharing.

**v.0.0.1** is the first private alpha. It was tested on an Intel Mac running macOS 14.8.7 with two KDE xrdp sessions and an Omarchy Sunshine session. [Release](https://github.com/jimdawdy-hub/sheprdr/releases/tag/v.0.0.1) · [Mac acceptance](https://github.com/jimdawdy-hub/sheprdr/pull/3#issuecomment-7265123596)

## Install on the Mac

You need an Intel Mac with macOS 14 or later, an Apple toolchain with Swift 6, Go 1.25 or later, Python 3.9 or later, Git, Make, CMake, pkg-config, and OpenSSL 3. Use Xcode or compatible Command Line Tools. The build detects Homebrew's `openssl@3` or uses `OPENSSL_ROOT_DIR` if set.

Clone the private repository with an account that has access, then build and verify the bundle.

```sh
git clone --branch v.0.0.1 https://github.com/jimdawdy-hub/sheprdr.git
cd sheprdr
make native-deps
make test-native
make package-mac
codesign --verify --deep --strict app/.build/Sheprdr.app
```

`make native-deps` builds the pinned FreeRDP and Moonlight dependencies. `make package-mac` produces the ad-hoc-signed Intel bundle at `app/.build/Sheprdr.app` with the Mac clipboard helper and runtime libraries.

### Configure and launch

1. Copy [config.example.toml](config.example.toml) to `~/.config/sheprdr/config.toml`. Keep any existing configuration and edit it in place if you are upgrading.
2. Set each remote tile's video `host`, port if applicable, and desktop dimensions. For xrdp, verify the server certificate's SHA-256 fingerprint through a trusted guest session and set `certificate_sha256` when a pin is required. For Sunshine, use the configured H.264 stream and the published desktop name.
3. For Cotal cards, set `[cotal]` to your installed Cotal CLI path and space. Under `[cotal.agent_tiles]`, map each agent's name to a tile ID. Unmapped agents appear under Mac.
4. Validate the file, then open `Sheprdr.app` in Finder.

```sh
mkdir -p "$HOME/.config/sheprdr"
if [ ! -e "$HOME/.config/sheprdr/config.toml" ]; then
  cp config.example.toml "$HOME/.config/sheprdr/config.toml"
fi
app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --check-config "$HOME/.config/sheprdr/config.toml"
open app/.build/Sheprdr.app
```

To try a separate file, run `app/.build/Sheprdr.app/Contents/MacOS/Sheprdr --native /path/to/config.toml` from the checkout.

## Use the workspace

- Select **Connect** on a remote tile. For xrdp, enter the guest credentials and use **Save in Keychain** if you want the app to reuse them. For Sunshine, approve the displayed PIN on the server during first pairing. Subsequent connections use the saved identity.
- Click the guest picture, its **Focus** button, or a mapped Cotal card to send input to that desktop. Roster cards show the last known state during an observer outage and refresh after reconnection.
- Use **Control–Option–Shift–Z** to toggle zoom and **Control–Option–Shift–M** to return to the Mac tile. Both shortcuts come from `[window]` in the example. **Shift–Control–Option–Q** detaches the focused Moonlight stream while preserving the guest desktop.

### Enable clipboard sharing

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

- `focused` shares newly copied text between the Mac and the focused guest.
- **Send current Mac text** sends a copy made before selecting the guest.
- `shared` passes new text among all configured clipboard peers. Choose this explicitly in `[clipboard]`.
- Clipboard transfers support UTF-8 plain text up to the configured `max_bytes` limit of at most 1 MiB.

## Known issues and limits

- This alpha targets Intel macOS. The acceptance run covered macOS 14.8.7. Sleep and wake remain untested.
- A saved Sunshine identity may prompt for Keychain access. If the stream times out while the prompt is open, approve it in the foreground and reconnect.
- Clipboard sharing needs a running owner in the intended guest login. A missing owner, ambiguous login, or untrusted SSH host makes sharing unavailable for that destination while video can continue.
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
