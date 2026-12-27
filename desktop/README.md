# Sheprdr for Linux

This Qt 6 client is a prototype. Files in this directory use GPL-3.0-only.
The existing Sheprdr bridges and Mac app retain their original licenses.

Build from the repository root with CMake 3.22+, a C++20 compiler, Qt 6.5+
Widgets, Network and Test, libsecret, pkg-config, OpenSSL 3, Opus, FFmpeg with libavcodec,
libavutil and libswscale, and the native bridge build dependencies. CMake downloads the hash-checked toml++
3.4.0 header on first configure.

```sh
make native-deps
cmake -S desktop -B desktop/build -DCMAKE_BUILD_TYPE=Release
cmake --build desktop/build --parallel 4
ctest --test-dir desktop/build --output-on-failure
desktop/build/sheprdr config.toml
```

Use the existing workspace format. Sheprdr shows the first RDP and first
Moonlight tile in file order. It ignores unrelated sections. Connect each
tile separately. Click its picture to direct keyboard and pointer input to
it. The green outline shows which tile has focus. Click outside the picture
to stop typing into that tile.

Click Connect, compare the SHA-256 fingerprint with the server and approve
it only if it matches. You can set `certificate_sha256` in the RDP profile.
The client asks for a password if the profile names a `username`. Omit it
for servers with their own login screen. Click New password to replace a
saved login. The client stores new approvals and
passwords in the system keyring. Tests use an in-memory store and a disposable
loopback server. No test needs a real desktop or a keyring.

For a Moonlight tile, use `kind = "moonlight"`, `codec = "h264"` and the
Sunshine app name, width, height and fps. Enter the displayed PIN on the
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
fails. RDP uses the pinned FreeRDP software graphics pipeline. To check the
video decoder separately with a synthetic red frame, run

```sh
ffmpeg -v error -f lavfi -i color=red:s=1280x720 -frames:v 1 -c:v libx264 \
  -tune zerolatency -f h264 -y desktop/build/red.h264
desktop/build/decoder_smoke desktop/build/red.h264
```

When the first picture is hardware decoded, the test forces a transfer error
on the second picture and requires software output for the next two pictures.
Append `'NVIDIA NVDEC'` to require an actual NVIDIA frame on the first pass.

A changed certificate blocks connection. After independently verifying a
planned certificate replacement, remove only the old approval in the
keyring. Look for the Sheprdr item whose account is `rdp/guest.example/3389`
or `sunshine/studio.example/47989`. Update any RDP fingerprint in the
workspace too. The next connection requires approval or pairing again.

The optional integration test uses a separate Sunshine process, two virtual
displays, a private network namespace with only loopback, a temporary home
and an in-memory credential store. It requires an Arch-style filesystem,
Bubblewrap, Xvfb, xdpyinfo, iproute2, Sunshine with X11 and software encoding,
and unprivileged user namespaces. From the repository root run
`desktop/tests/isolated.sh`. The test checks Moonlight input at the bridge
boundary. It has no access to the system input devices.

Run `desktop/tests/isolated.sh desktop/build measure` to measure RDP only,
both tiles, then Sunshine only. Each stage warms up for two seconds and
samples five times for five seconds. The client counts new frames painted
in each Qt widget. CPU includes the Qt test process and its Moonlight helper.
One busy logical CPU counts as 100%. The two servers and both virtual displays
run in separate processes and are excluded. Both sources target 1280×720
at 30 fps. RDP changes a 64×64 patch. Sunshine streams a moving rectangle.
