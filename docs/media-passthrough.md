# Microphone and camera passthrough

Proposed design for [Sheprdr #42](https://github.com/jimdawdy-hub/sheprdr/issues/42).
The first target is an Intel Mac connecting to a compatible Windows 11 host over
native RDP. The shared design must also support a future Windows client.
The features and performance targets below still need hardware verification.
The Mac app has separate opt-in [microphone](#test-the-mac-microphone) and
[camera](#test-the-mac-camera) test paths. Camera checks with a simulated
desktop do not establish compatibility with Windows or a physical camera.

## What the user can do

Join a meeting on one remote desktop and keep working on another. Choose where
the microphone and camera go independently of keyboard focus and speaker playback.
Only the chosen connection may receive each stream. A guest application can
request a device, but only the local user can authorize sharing.

### Controls

- Place microphone and camera buttons beside the existing speaker in each tile
  header. Both start off. Click to share or stop. Use the context menu to select
  a device or camera quality. Identify the destination before requesting access.
- Show each device as **Off**, **Waiting for permission**, **Ready** (available
  to the guest), or **Capturing** (the guest has opened the stream). Give each
  state a distinct icon, accessible label and tooltip. Explain unavailable,
  denied and reconnect-required states and offer a next action.
- Keep a workspace banner visible while either device is shared, including
  while Ready. Name the destination of each device and provide **Stop All**.
  Preserve the indicator in zoom and pop-outs. Use macOS's recording indicators
  for active capture. Defer a custom menu bar item.
- Expose Share Microphone, Share Camera, Stop Sharing Microphone, Stop Sharing
  Camera, Stop All Media Sharing, Select Microphone and Select Camera in the
  command palette and shortcut editor.
- In **Settings → Audio & Video**, choose default devices, test microphone level,
  preview the camera, select quality and set focus or visibility preferences.
  Permit per-desktop overrides. Test and preview require an explicit start, are
  local only, and end on dismissal. Opening Settings never starts capture.

### Routing rules

| Event | Expected behavior |
| --- | --- |
| Switch focus, change layout, pop out, minimize or switch apps | Keep sharing with the original desktop unless the user enabled a stop preference. |
| Mute speakers or change Audio Follows Focus | Leave microphone and camera routing unchanged. |
| Start keyboard broadcast | Never include media in broadcast. |
| Share a device already in use by another desktop | Ask to move it, naming both desktops. Cancel leaves the original session untouched. Stop the old stream before attaching the new one. |
| Remote app releases a device | Close physical capture and return to Ready while the local grant remains valid. |
| Local stop, screen lock, user switch, sleep, disconnect, connection replacement or quit | Revoke affected grants, discard queued samples and release devices. Unlock, wake and reconnect leave sharing Off. A late permission reply cannot restart capture. |
| Unplug, revoke permission or lose a device | Stop the affected stream, notify the user and require explicit reselection. Never switch silently to another source. |

A physical device has at most one remote owner. Microphone and camera can go
to different desktops. A local preview must never take over another session's
device or send preview samples to a guest.

## Architecture

Use the [shared C controller](../bridges/media-bridge/include/sheprdr_media.h)
for ownership, authorization, bounded queues and shutdown. Keep UI and
platform objects behind adapters. Swift, Qt and a future Windows frontend must
be able to call the same interface without depending on one another.

Run `make test-native-media` without Apple frameworks or a remote desktop.
The controller permits one microphone route and one camera route per workspace.
A local request reserves a route until denial or Stop. To move a device, the
UI must confirm the move, revoke the old grant, and release the old source
before it requests the new one. A guest open and permission together issue a
capture ID. Save it with the source. Never fetch a fresh ID for an old callback.

The controller keeps up to 100 ms of complete mono PCM packets, room for
one unfinished packet and only the latest video frame. It drops input on lock
contention. Every audio sample expires at 100 ms, including the unfinished
packet. Video expires at 250 ms. Measure end-to-end latency separately.

| Client | Capture | Echo control to evaluate | Hardware H.264 candidate | Local preferences |
| --- | --- | --- | --- | --- |
| macOS | AVAudioEngine/Core Audio and AVFoundation | Apple voice processing | VideoToolbox | UserDefaults |
| Linux | PipeWire and V4L2 as appropriate | PipeWire audio processing | VA-API or supported hardware encoder | Per-user local state |
| Windows | WASAPI and Media Foundation | Windows audio processing where supported | Media Foundation hardware transforms | Per-user local state |

The controller issues a grant per device, tile and connection generation. Check
it again when permission completes, when the guest opens a stream and before
handing data to the transport. Reject callbacks from retired generations, even
if the same tile ID reconnects. Invalidate the grant before asynchronous teardown.
Never block a capture callback on network I/O. Bound queues, drop stale frames
and keep media samples and device identifiers out of logs.

### RDP integration

Extend the [existing FreeRDP bridge](../bridges/freerdp-bridge/rdp_session.c)
using its static `sys:sheprdr` speaker provider as the pattern. Preserve RDPSND
playback. Provide app-controlled devices for AUDIN (MS-RDPEAI) and RDPECAM.
FreeRDP handles the wire protocols. Sheprdr owns device selection, opening,
closing, routing and permissions. Never fall back to a provider that opens
devices outside these controls.

The [dependency build](../scripts/build-deps.sh) pins FreeRDP at
`65bcca1913a28cbdd7eb913599f692bd2b707991`. Keep macOS builds free of new
FFmpeg and swscale dependencies and keep `WITH_MACAUDIO=OFF`. Recheck these
integration points whenever the pin changes.

- [AUDIN's device API](https://github.com/FreeRDP/FreeRDP/blob/65bcca1913a28cbdd7eb913599f692bd2b707991/include/freerdp/client/audin.h)
  is public. Test a custom provider that negotiates without opening Core Audio.
  Require local authorization, OS permission, current session ownership and a
  [guest open request](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpeai/97db7244-249b-4a79-ad50-7e45e2f760a0)
  before capturing. While Off, refuse the request or supply synthetic silence
  if needed to preserve the channel. Verify that an already-open guest stream
  can be muted and resumed without a reconnect.
- The [camera hardware interface](https://github.com/FreeRDP/FreeRDP/blob/65bcca1913a28cbdd7eb913599f692bd2b707991/channels/rdpecam/client/camera.h)
  is internal to the channel. Isolate any version-specific adapter in the RDP
  bridge. Advertise only the selected camera. The pinned
  [enumerator](https://github.com/FreeRDP/FreeRDP/blob/65bcca1913a28cbdd7eb913599f692bd2b707991/channels/rdpecam/client/camera_device_enum_main.c)
  sends device-added notifications during negotiation. Verify runtime removal
  and re-addition separately. Protocol support alone does not establish that
  FreeRDP and the receiving app handle both.
- Prefer live changes. If enabling a channel needs a fresh connection, explain
  why and offer an explicit reconnect. Stopping capture must always work locally
  without reconnecting or waiting for a guest acknowledgment.

### Reproduce the microphone experiment

Run `make native-deps` and `make test-native-rdp`. The
[AUDIN test](../bridges/freerdp-bridge/tests/audin_test.c) opens two in-memory
guest channels against the pinned FreeRDP client. It checks the actual outgoing
PCM bytes at 48 and 16 kHz. It also replays stereo-only PCM offers from a
[Windows log](https://github.com/FreeRDP/FreeRDP/issues/7592) and
[xrdp](https://github.com/neutrinolabs/xrdp/blob/v0.10.6/sesman/chansrv/audin.c).
For those offers, capture mono at 44.1 kHz and let FreeRDP duplicate each
sample into both channels. Forcing mono on the wire rejects both offers.
The selected guest receives a synthetic packet
after permission. Both guests receive silence while sharing is off. The test
also stops and resumes sharing on one open channel.

The [provider](../bridges/freerdp-bridge/rdp_audin.c) runs on the RDP worker
when the Mac enables microphone support before connecting. The worker wakes
on submitted audio and paces silence while the guest has an open channel
without a grant. Synchronous dynamic channels keep sends, format changes
and close on that worker. They also change scheduling for other channels
on that connection, including graphics. Existing connections retain their
original channel settings until reconnect.

The [Mac input](../app/Sheprdr/Tiles/MacMicrophone.swift) uses the selected
input and the current Mac output for Apple's voice processing. Changing the
output stops the microphone. Share or test again to use the new output.
Sheprdr requests Apple's [minimum ducking level](https://developer.apple.com/documentation/audiotoolbox/auvoiceiootheraudioduckinglevel/min)
with voice-triggered ducking disabled. Check the actual volume with speakers.

A separate worker resamples mono audio to the guest rate, then submits up to
100 ms once per callback. The transport assembles guest packets and preserves
each callback's timestamp. A delayed read can discard an old fragment without
discarding the fresh audio that followed it. A guest requesting a full 100 ms
per packet leaves little time for scheduling delays before samples expire.
Each new capture gets a fresh converter, rate, packet size and capture ID.
Stop invalidates the ID before shutting down the audio unit.

### Test the Mac microphone

Use the packaged app on an Intel Mac. In **Settings → Audio & Video**, enable
microphone sharing for new RDP connections. Connect or reconnect to a
Windows 11 host or a Linux desktop running xrdp. The host must allow microphone
redirection. Record the build, OS versions, input type and results separately
for each host type.
**A pass on Linux with xrdp does not cover Windows.** A second desktop helps
check isolation.

Use the **Zoom self-test** for a real-world check of call quality. Also use
a continuous recording on the remote desktop to verify silence after Stop All
and screen lock. Choose Windows Sound Recorder or a Linux audio recorder and
select the redirected microphone. Keep recordings local and use short,
non-sensitive phrases.

1. **First permission prompt.** If macOS has yet to ask, run this before
   the local test. Leave **Stop sharing when I switch desktops or apps** off.
   Start recording on the remote desktop. Click Share and confirm the
   desktop. While macOS is asking for microphone access, lock the Mac
   with Control–Command–Q.
   Unlock, allow access and speak. Expect Off, no recording indicator for
   Sheprdr and silence in the recording until you explicitly share again.
   Close the recorder. If another first-use prompt is available, repeat
   with the focus option on and record whether the prompt itself cancels
   sharing.
2. **Local test.** Open Settings → Audio & Video. Check that opening the
   page leaves the microphone idle. Click Test Microphone, grant access,
   speak and check the meter. Leave the tab and check the Mac recording
   indicator. If you deny access, confirm that the desktop still works and
   the app offers to open System Settings.
3. **Zoom self-test (recommended for call quality).** Share the microphone
   with the remote desktop and unmute that tile’s speaker. Open Zoom on
   the remote desktop and select the redirected microphone. Run the
   [Zoom microphone test](https://support.zoom.com/hc/en/article?id=zm_kb&sysparm_article=KB0062765)
   in a test meeting or under **Settings → Audio**. Speak a short phrase
   and listen to the replay. Repeat while scrolling quickly on the remote
   desktop. Listen for missing words, gaps or distortion. Close Zoom and
   click **Stop All** before the recorder checks.
4. **Guest request first.** Start the remote recorder with the redirected
   input selected. Expect silence and no Mac capture while sharing is Off.
   Click the tile’s microphone button and approve the named desktop.
   Check the banner and speak. Keep recording while
   you click **Stop All**, say a different phrase, then resume sharing on
   the same connection and speak again. Play back the recording. The first
   and last phrases should be audible and the middle one silent. Repeat
   with a browser that has permission to record on the guest. Stop sharing
   and close both recording apps.
5. **Permission first.** With all guest recording apps closed, grant sharing.
   Check for Ready and an idle device. Open a recorder and look for Capturing.
   While capturing, open Connection Doctor on that tile. Record the negotiated
   rate, frames per packet, Mac callback size and peak, dropped callbacks and
   discarded samples. Repeat during fast scrolling. Close the recorder and
   check whether the guest releases the channel.
6. **Isolation.** Keep two desktops open. Try focus changes, zoom, a pop-out,
   speaker mute and keyboard broadcast. Check that only the named desktop
   receives speech. Cancel a move, then approve it. Confirm the first guest
   falls silent before the second receives sound. Stop from a pop-out.
7. **Lock and recovery.** Start recording on the remote desktop and keep
   the recorder running throughout the check. Speak while sharing, lock
   the Mac, then speak again while locked and after unlocking.
   Confirm that the banner disappears and sharing stays Off. Share again
   and speak. On playback, verify silence from lock until the new Share.
   Check that locking also stops the local meter. Try a user switch, sleep,
   disconnect, reconnect, quit and unplug separately. Check that the input
   is released and no other device takes over. Each restart requires another
   Share action. Check that a host refusing redirection leaves the ordinary
   desktop usable.
8. **Devices and echo.** Try built-in, USB, wired and Bluetooth inputs. Confirm
   capture uses the selected input and the picker hides temporary voice
   devices. Play sound from two desktops and compare volume before,
   during and after capture. Change the Mac output, check the explanation
   and verify automatic retries and pending pastes can finish with the
   warning open. Share again. Speak in a call with Mac speakers on and a
   remote listener checking for echo. Mute the last audible desktop while
   talking. Check for gaps, added latency and the delay between Stop and
   hardware release. Compare results across host types, especially with
   the larger packets used by xrdp.

For the graphics comparison, repeat the same scrolling and typing workload
with identical resolution, network and host. Start each run with a new RDP
connection. Compare support disabled, support enabled with sharing Off, and
active capture. Use the [frame counters](../README.md#test-and-troubleshoot) by launching the app
from the checkout with `SHEPRDR_FRAME_STATS=1 app/.build/Sheprdr.app/Contents/MacOS/Sheprdr`.
Compare changes in `rdp.drawn` and `rdp.coalesced` over equal intervals within
each connection generation. Measure keypress-to-display delay separately,
for example by filming the key and screen together. Frame counters alone
cannot measure typing delay.

### Test the camera transport

Run `make native-deps` and `make test-native-rdp`. The
[camera test](../bridges/freerdp-bridge/tests/camera_test.c) loads the same
RDPECAM client as the RDP bridge. It simulates the guest and uses synthetic
frames. It checks the bytes of a raw 640 × 360 NV12 picture and compressed
1280 × 720 H.264 pictures. Neither test opens a physical camera.

Set `SheprdrRDPOptions.camera` to the connection's media session before
connecting. Leave it null to omit the channel. Microphone support is
independent. Both inputs on one desktop use the same media session.

After local approval the [adapter](../bridges/freerdp-bridge/rdp_camera.c)
announces **Sheprdr Camera** on the existing connection. Stop discards queued
frames, retires the stream, and sends a
[device removal message](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpecam/81646cf8-0602-4ed4-ba3b-b8bae18f29e2).
Sharing again creates a new channel name. Late requests on the old channel
cannot open or close its replacement. Windows Camera and Zoom have
shown live video on a Windows 11 host. Check Chrome, and removal during a
meeting, before relying on them.

Use `sheprdr_media_request_camera` to fix the H.264 dimensions and frame rate
for one grant. Start the encoder only when the guest opens that grant.
Submit pictures in decoding order with the capture ID saved at startup.
Use `sheprdr_rdp_clock_ms` to timestamp each frame before encoding. Keep
the sequence number with that frame until its callback runs. VideoToolbox
on Intel can hold one picture until the next input arrives. The Mac allows
two pictures in the encoder and asks it to finish any still pending at 200 ms.
Forcing it to finish after every picture made each one a full keyframe.

The controller holds one encoded picture and discards it at 250 ms. Check
`sheprdr_media_video_ready` before encoding. If the guest takes 125 ms or
more between pictures, wait for its next request so the encoder and queue
don't each add another interval of delay. After a drop or an expired reference,
the next picture must be independently decodable.
Force a keyframe with parameter sets if `sheprdr_media_submit_video` returns
false and the capture ID is still current.

The RDP worker handles camera announcements, sample requests, writes, and
idle release. A failed camera write stops camera sharing on that connection.
Reconnect before trying again. Recheck the private FreeRDP stream and
listener callbacks whenever the pinned version changes.

Windows can open several channels to one redirected camera. In a
[Windows trace](https://github.com/FreeRDP/FreeRDP/issues/12689#issuecomment-4324767959),
the desktop queries formats and properties on two channels, starts the
stream on a third, and requests pictures on a fourth. The bridge sends
each picture back on the requesting channel. Closing a discovery channel
leaves the stream running. A dedicated picture channel can open before
or after the stream starts. A [guest Stop](https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-rdpecam/b12a2490-96bd-405f-bdb9-c7c3033a3d08)
discards queued pictures and pending requests. The same channels can
restart with a new Start and a fresh picture request. **Stop All** on the
Mac revokes every channel for that share.

### Test the Linux sender

Use an unreleased Linux build with the [sharing controls](../desktop/README.md#share-a-linux-microphone-or-camera).
These checks need a physical webcam and microphone on the Linux computer,
a compatible RDP guest and a local user at the keyboard.

1. On Plasma or GNOME, test an X11 and a Wayland login separately. On
   Omarchy, run Sheprdr on native Wayland and check both the
   [manual lock](https://github.com/omacom/omarchy/blob/v4.6.3/bin/omarchy-system-lock#L8)
   and the [idle lock](https://github.com/omacom/omarchy/blob/v4.6.3/shell/plugins/services/idle/Service.qml#L91-L99).
   Confirm an XWayland launch on Hyprland keeps both inputs off.
   Start with both inputs off. Enable the channels, reconnect and cancel
   the sharing prompt. Check that the remote app gets no sound or video.
2. Share with Windows, then with an xrdp desktop configured for both
   inputs. Check speech, echo and video in a call and try each quality.
   Confirm each device opens only with approval and guest demand. Stop
   and share again. Check the camera light and listen for silence after Stop.
3. With two desktops connected, switch focus, mute speakers and test a
   canceled move and a confirmed move. Confirm the old desktop loses
   access before the new one receives samples.
4. Test lock, user switch and sleep during confirmation and during capture.
   Check both devices stop and stay off on return. Repeat for disconnection,
   reconnect, quit and unplug. Check that losing one input never selects a
   different device. Record results separately for each desktop environment.

### Receive the Mac camera on Arch Linux

The [Arch package](../README.md#install-on-arch-linux-or-omarchy) includes
the [receiver](../scripts/xrdp_camera.py) and a systemd user service
(a background task that runs under your account). Installation leaves the
service off and your camera devices unchanged. The receiver uses
[xrdp's channel API](https://github.com/neutrinolabs/xrdp/blob/v0.10.6.1/xrdpapi/xrdpapi.c)
and supports all three quality settings. It does not open a network port or save pictures.

1. On the **remote Linux desktop**, install Sheprdr and use `xrdp` 0.10.6.1
   with dynamic channels enabled. For camera support, install `python`,
   `ffmpeg`, `v4l-utils`, `v4l2loopback-dkms` (the virtual camera driver)
   and the header package for the running kernel.
2. Reserve a private virtual camera for the desktop user. Only use these
   commands if there are no existing loopback cameras and `/dev/video42` is free.
   Load the driver with
   `sudo modprobe v4l2loopback devices=1 video_nr=42 card_label='"Sheprdr Camera"' exclusive_caps=1`.
   Confirm that `cat /sys/devices/virtual/video4linux/video42/name`
   shows **Sheprdr Camera** before changing permissions. For this boot,
   run `sudo chown "$USER" /dev/video42` and `sudo chmod 600 /dev/video42`.
   The receiver refuses a shared device.
3. Enable the receiver from inside the xrdp desktop as the user who owns
   the camera. Close any manual receiver first. The desktop needs to pass
   `DISPLAY` and `XRDP_SESSION` to the systemd user manager, as KDE Plasma does.

   **Already installed by hand?** A file at
   `~/.config/systemd/user/sheprdr-camera.service` overrides the packaged
   service. You can keep using it. To switch, stop sharing on the Mac, run
   `systemctl --user disable --now sheprdr-camera.service` and move that file
   to a backup location. Then run the commands below.

   ```sh
   systemctl --user daemon-reload
   systemctl --user enable --now sheprdr-camera.service
   systemctl --user is-active sheprdr-camera.service
   ```

   Expect `active`. The receiver waits in the background across stops and
   reconnects. It opens the virtual camera only when you share from the Mac.
   Use one xrdp desktop per Linux user. Startup after a fresh login is untested.
   Check `journalctl --user -u sheprdr-camera.service` if the camera is missing.
   To return to manual use, run `systemctl --user disable --now sheprdr-camera.service`.
   For a single share without the service, run `/usr/lib/sheprdr/sheprdr-camera`
   (or `python3 scripts/xrdp_camera.py` from source) inside xrdp.
   Leave the terminal open and share within two minutes.
4. Enable camera sharing on the Mac and reconnect once. On the Linux tile,
   choose **Share Camera**. Wait for **Sending** and give the virtual camera
   a moment to become available before launching Zoom. Select **Sheprdr Camera**.
   If Zoom opened first and the camera is missing, quit Zoom completely and
   reopen it. Try one camera app at a time. Other processes running as this
   Linux user can read the same virtual camera during a share.
5. Click **Stop All** on the Mac to release the camera. Closing Zoom alone
   leaves the camera on. To share again with the service, just choose
   **Share Camera** on the Mac. No Linux app launch is needed.

**Installing from source?** Skip the Arch package in step 1. Before step 3,
run these commands from the repository root to install your own copy.

```sh
install -Dm755 scripts/xrdp_camera.py ~/.local/bin/sheprdr-camera
install -Dm644 scripts/sheprdr-camera.service ~/.config/systemd/user/sheprdr-camera.service
```

The xrdp API delivers a byte stream. The receiver uses the next picture's
header to identify the end of the current picture. It discards the last
buffered picture when sharing ends. Run `python3 -B scripts/tests/test_xrdp_camera.py`
to test the receiver without a desktop or physical camera.

### Test the Mac camera

Use an Intel Mac and a Windows 11 RDP host that allows camera redirection.
Record the app revision, operating systems, camera type, and guest app for
each check. Keep test footage and private device identifiers out of logs.

1. Open **Settings → Audio & Video**. Check that connecting and opening
   Settings leave the camera light off. Select **Preview Camera**. Deny access
   once and check that the desktop still works. Allow access and repeat.
   Confirm local video stops on tab change, minimize, hide, or close.
2. Enable camera sharing for new connections and reconnect. Choose **More →
   Select Camera** for a desktop override. Share from the tile. Lock the Mac
   while the permission prompt is open. Answering after unlock must leave
   sharing off. Repeat with a live camera, then with sleep and user switching.
3. Share again. **Waiting for desktop support** means no announcement has
   gone out. Check host redirection policy if this persists. Expect this
   state with xrdp until the receiver starts. **Ready** means the camera announcement was sent. Check
   what Windows actually lists before opening an app.
4. Choose **Sheprdr Camera** in Windows Camera, then in Chrome. Check opening,
   closing, switching apps, and opening the second app before closing the first.
   Check that one stream can use several channels and that a competing
   stream cannot interrupt it. Open **More → Connection Doctor**. Reopen it
   for a new reading. **Latest capture** resets when capture starts again.
   **Since sharing** keeps the number of starts, pictures sent, requests
   and refusals across retries. If the camera light blinks, close the
   Windows camera app, leave sharing on and check these counts. **Sent**
   counts pictures written to the remote connection. Check the picture
   in the Windows app itself to confirm playback.
   Confirm the light goes out after the guest stops requesting pictures. Click Stop,
   record when video ends and when the device disappears, then share again
   without reconnecting.
5. With two desktops, cancel a move and verify the first still receives
   video. Approve the move and verify only the second receives video.
   Share the microphone to the other desktop. Check the banner in a pop-out,
   mute the speaker, then use **Stop All**. Disconnect, unplug and reconnect
   the camera separately. Each requires a new local Share action.
6. Try Low, Balanced and High with built-in and external cameras. A camera
   without the requested mode or a Mac without a hardware encoder should
   report a problem. At Low, check a 4:3 camera for black side bars and
   correct proportions. Compare CPU use while Off, previewing, Ready and
   Capturing. Check how closely video follows speech on a slower connection,
   then record frame loss and hardware release time during the meeting test below.

The [Mac capture adapter](../app/Sheprdr/Tiles/MacCamera.swift) requests
[hardware encoding](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder)
and checks the encoder in use. Preview uses a separate local capture session.
Video sharing and quality preferences stay on the Mac. This implementation
offers three presets. Custom settings in the proposed TOML format below are
still pending.

### Audio and camera quality

Integrate acoustic echo cancellation in the first microphone milestone. The
[Mac audio engine](../app/Sheprdr/Tiles/DesktopAudio.swift) is shared across
desktops. [Apple voice processing](https://developer.apple.com/videos/play/wwdc2019/510/)
requires a stopped engine when changing modes. Test graph changes with two
audible desktops and verify that muting the last speaker leaves an active
microphone working. Test speaker echo with a remote listener.

Opening a [Bluetooth headset microphone](https://support.apple.com/en-us/102217)
can reduce playback quality. Keep physical input closed while idle, including
when the Settings meter is hidden. Support separate input and output choices.

| Camera preset | Maximum resolution | Maximum frame rate |
| --- | --- | --- |
| Low bandwidth | 640 × 360 | 15 fps |
| Balanced, default | 1280 × 720 | 30 fps |
| High | 1920 × 1080 | 30 fps |
| Custom | Supported by device and guest | Negotiated |

Evaluate the pinned [NV12 conversion path](https://github.com/FreeRDP/FreeRDP/blob/65bcca1913a28cbdd7eb913599f692bd2b707991/libfreerdp/codec/video.c)
and [VideoToolbox encoder](https://github.com/FreeRDP/FreeRDP/blob/65bcca1913a28cbdd7eb913599f692bd2b707991/libfreerdp/codec/h264_videotoolbox.m)
before writing an encoder. Verify actual hardware use. If unavailable, try
efficient negotiated MJPEG or lower resolution and frame rate. Report
unsupported combinations instead of silently starting CPU-heavy H.264 encoding.

Target 44.1 kHz mono for the Windows and xrdp offers above, with 48 kHz
when negotiated. Aim for under 100 ms additional
microphone latency on a LAN, camera startup under 3 seconds and camera latency
under 250 ms. Block new media delivery immediately on Stop and aim to release
hardware within 250 ms. Measure these independently of packets already in flight.

## Permissions and settings

Request each permission separately, only after a local action. Explain the
destination and how to stop. Add `NSMicrophoneUsageDescription` and
`NSCameraUsageDescription` to [Info.plist](../app/Info.plist). For hardened
runtime builds, verify the signed app carries `com.apple.security.device.audio-input`
and `com.apple.security.device.camera`. Test after replacing an ad-hoc signed
build because macOS may reassess earlier grants. See Apple's
[capture permissions](https://developer.apple.com/documentation/bundleresources/requesting-authorization-for-media-capture-on-macos)
and [hardened runtime](https://developer.apple.com/documentation/security/hardened-runtime).

Denial, a busy device or an unsupported guest must leave the ordinary desktop
usable. Offer Open System Settings for denied permissions. Show device availability,
permissions and negotiated channels in Connection Doctor.

The proposed shared `config.toml` settings allow each tile to override camera quality.

```toml
[media]
camera_quality = "balanced"
camera_fps = 30
stop_on_focus_loss = false
stop_when_hidden = false

[[tiles]]
id = "office"
label = "Office PC"
kind = "rdp"
camera_quality = "high"
```

Keep device identifiers and per-tile device choices local to each machine.
Never persist a live sharing grant. Preserve existing settings, comments and
unknown sections when any client edits the workspace.

## Phase 0 decisions before production UI

Record each result in the issue or PR. Use a real Intel Mac and a compatible
Windows 11 RDP host for end-to-end checks. Evaluate microphone and camera
independently so camera work cannot hold up a working microphone.

| Check | Evidence required to proceed |
| --- | --- |
| Custom microphone | AUDIN registers and delivers test audio with FreeRDP Mac audio disabled. |
| Live microphone | An open request while Off leaves the device closed. Windows can start and stop receiving real audio mid-session without reconnecting. |
| Echo control | A remote listener can converse on MacBook speakers without sustained echo or interruption to other desktops. |
| Camera provider | A custom RDPECAM provider builds and streams on macOS without FFmpeg. |
| Encoder | VideoToolbox reports hardware encoding on the Intel test machine under load. |
| Camera changes | Windows Camera and Chrome detect addition, removal and re-addition. Moving the device between two sessions leaves only one receiver. |
| Isolation | A second tile, late callbacks and automatic reconnect cannot acquire an existing grant. |
| Portability | The shared controller and synthetic device tests compile and run without Apple frameworks. |

If a check fails, document the limitation and resolve the affected design before
promising that capability. In particular, distinguish live device removal from
stopping delivery while a guest still lists the device.

## Code review gates

Record the revision, test evidence, and verdict for each gate. Claude reviews
all four. Invite Footnote when available. His findings are advisory and never
hold up a gate. Fix confirmed blockers with a regression test. Keep hardware
results separate from synthetic tests.

| Gate | Review point | Evidence |
| --- | --- | --- |
| 1 | Shared controller, before adding providers | Two desktops, independent owners, denied and late permission, Stop All, queued samples, and replacement connections. |
| 2 | Microphone path | Custom AUDIN registration, negotiated audio, and stop and resume on an open channel. Verify ordinary speaker playback still works. |
| 3 | Camera path | Selected camera only, guest open and close, bounded frames, and immediate local stop. Record what the guest still lists. |
| 4 | Final pull requests | Claude and Spark each review the final changes together, including build results, limitations, and remaining hardware checks. The project owner initiates Spark's review. |

Gates 2 and 3 can proceed independently after gate 1. A provider needs its
own Phase 0 hardware evidence before production controls can ship.

## Delivery and acceptance

1. **Intel Mac microphone.** Land the controller, AUDIN provider, permissions,
   echo control and tile controls. Verify Windows Sound Recorder and a browser
   with built-in, wired, USB and Bluetooth devices. Check the idle input state.
2. **Intel Mac camera.** Add the camera provider, preview and quality controls.
   Test built-in and external cameras separately. Run a 30-minute meeting with
   both devices and four connected desktops. Measure CPU, thermal behavior,
   dropped frames, latency and release time.
3. **Apple Silicon and Linux guests.** Repeat Mac acceptance checks. Test
   [xrdp microphone redirection](https://github.com/neutrinolabs/xrdp/wiki/How-to-set-up-audio-redirection)
   with the required audio modules. Verify the optional xrdp camera receiver
   separately from built-in Windows camera redirection.
4. **Linux client.** [Check the Linux sender](#test-the-linux-sender) on
   physical hardware, including X11 and Wayland lock behavior.
5. **Windows client.** Implement the Windows adapters independently of the
   frontend framework. Test Windows-to-Windows RDP and microphone redirection
   to a compatible xrdp guest.
6. **Sunshine feasibility.** Track separately from RDP. Verify both ends of the
   transport before advertising support. Review the
   [upstream microphone roadmap](https://github.com/LizardByte/roadmap/issues/56)
   before considering a guest companion.

Use small PRs. Write focused failing tests first with synthetic devices and
disposable servers. Cover permission denial, stale permission replies, unplug,
Stop All, screen lock, user switch, sleep, quit, reconnect, focus changes,
broadcast and two concurrent desktops. Verify that only the intended guest
receives each device. Retest speaker playback, clipboard, display and
keyboard routing, plus existing Mac
and Linux builds. Record real hardware results separately from simulated tests.
