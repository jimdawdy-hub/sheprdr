# Sheprdr for Linux

This Qt 6 client is a prototype. Files in this directory use GPL-3.0-only.
The existing Sheprdr bridges and Mac app retain their original licenses.

Build from the repository root with CMake 3.22+, a C++20 compiler, Qt 6.5+
Widgets, Network and Test, libsecret, pkg-config, OpenSSL 3, Opus and the
native bridge build dependencies. CMake downloads the hash-checked toml++
3.4.0 header on first configure.

```sh
make native-deps
cmake -S desktop -B desktop/build -DCMAKE_BUILD_TYPE=Release
cmake --build desktop/build --parallel 4
ctest --test-dir desktop/build --output-on-failure
desktop/build/sheprdr config.toml
```

Use the existing workspace format. This build shows the first RDP tile.
Click Connect, compare the SHA-256 fingerprint with the server and approve
it only if it matches. You can set `certificate_sha256` in the RDP profile.
The client asks for a password if the profile names a `username`. Omit it
for servers with their own login screen. The client stores new approvals and
passwords in the system keyring. Tests use an in-memory store and a disposable
loopback server. No test needs a real desktop or a keyring.
