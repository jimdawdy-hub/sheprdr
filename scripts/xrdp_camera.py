#!/usr/bin/env python3
"""Receive explicitly shared Sheprdr cameras inside the current xrdp session."""
from contextlib import contextmanager
import ctypes
import fcntl
import os
from pathlib import Path
import re
import select
import socket
import struct
import subprocess
import sys


OUTPUT = Path("/dev/video42")
DEVICE = Path("/sys/devices/virtual/video4linux") / OUTPUT.name
MAX_PICTURE = 1920 * 1080 * 2


def channel(name):
    """Open an xrdp dynamic channel and keep a duplicate of its Unix socket."""
    api = ctypes.CDLL("/usr/lib/xrdp/libxrdpapi.so.0")
    api.WTSVirtualChannelOpenEx.restype = ctypes.c_void_p
    handle = ctypes.c_void_p(api.WTSVirtualChannelOpenEx(ctypes.c_uint(-1), name, 1))
    if not handle:
        raise OSError("Enable camera sharing on the Mac and reconnect this xrdp desktop.")
    try:
        data, size = ctypes.c_void_p(), ctypes.c_uint()
        if not api.WTSVirtualChannelQuery(handle, 1, ctypes.byref(data), ctypes.byref(size)):
            raise OSError("xrdp did not provide a channel socket.")
        try:
            if size.value != ctypes.sizeof(ctypes.c_int) or not data:
                raise OSError("Invalid xrdp channel socket.")
            fd = ctypes.c_int.from_address(data.value).value
            sock = socket.fromfd(fd, socket.AF_UNIX, socket.SOCK_STREAM)
            sock.settimeout(5)
            return sock
        finally:
            api.WTSFreeMemory(data)
    finally:
        api.WTSVirtualChannelClose(handle)


def read(sock, length):
    data = bytearray()
    while len(data) < length:
        chunk = sock.recv(length - len(data))
        if not chunk:
            raise ConnectionError("Desktop disconnected.")
        data.extend(chunk)
    return bytes(data)


def expect(sock, message):
    if read(sock, len(message)) != message:
        raise ValueError("Unexpected camera response.")


def camera_name(control):
    expect(control, b"\x02\x05" + "Sheprdr Camera\0".encode("utf-16le"))
    name = b""
    while len(name) < 32:
        byte = read(control, 1)
        if byte == b"\0":
            if re.fullmatch(rb"SheprdrCamera[0-9a-f]{1,16}", name):
                return name
            break
        name += byte
    raise ValueError("Invalid Sheprdr camera channel.")


def start_stream(device):
    device.sendall(b"\x02\x07")  # ActivateDeviceRequest
    expect(device, b"\x02\x01")
    device.sendall(b"\x02\x0b\0")  # MediaTypeListRequest, stream zero
    expect(device, b"\x02\x0c")
    description = read(device, 26)
    for width, height, fps in [(640, 360, 15), (1280, 720, 30), (1920, 1080, 30)]:
        if description == struct.pack("<B6IB", 1, width, height, fps, 1, 1, 1, 1):
            device.sendall(b"\x02\x0f\0" + description)
            expect(device, b"\x02\x01")
            return fps
    raise ValueError("Expected one of Sheprdr’s H.264 camera presets.")


def pictures(control, device, events=None):
    # xrdp drops message boundaries. Each Sheprdr SampleResponse starts with
    # stream zero and a four-byte Annex B start code, absent inside encoded data.
    start = b"\0\0\0\x01"
    header = b"\x02\x12\0" + start
    request = b"\x02\x11\0"
    pending = bytearray()
    first = True
    stop = [control] if events is None else [control, events]
    while not select.select(stop, [], [], 0)[0]:
        device.sendall(request)
        while True:
            ready = select.select([*stop, device], [], [], 5)[0]
            if control in ready or events in ready:
                return  # Removal or disconnect. Never follow a replacement grant.
            if not ready:
                raise TimeoutError("No camera picture for five seconds.")
            chunk = device.recv(65536)
            if not chunk:
                return
            offset = max(0, len(pending) - len(header) + 1)
            pending.extend(chunk)
            if first:
                if len(pending) < len(header):
                    continue
                if not pending.startswith(header):
                    raise ValueError("Expected an H.264 camera picture.")
                del pending[:len(header)]
                first = False
                break
            end = pending.find(header, offset)
            if end != -1:
                if not 0 < end <= MAX_PICTURE - len(start):
                    raise ValueError("Invalid camera picture size.")
                yield start + pending[:end]
                del pending[:end + len(header)]
                break
            if len(pending) >= MAX_PICTURE + len(header):
                raise ValueError("Oversized camera picture.")


def publish(control, device, fps, events=None):
    command = [
        "ffmpeg", "-nostdin", "-loglevel", "error", "-probesize", "32", "-threads", "1",
        "-max_pixels", str(1920 * 1088), "-f", "h264", "-framerate", str(fps),
        "-i", "pipe:0", "-pix_fmt", "yuyv422",
        "-fps_mode", "passthrough", "-f", "v4l2", str(OUTPUT)
    ]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as decoder:
        ready = False
        try:
            for picture in pictures(control, device, events):
                decoder.stdin.write(picture)
                decoder.stdin.flush()
                # Zoom can cache an empty camera list if opened before the first frame.
                if not ready and (DEVICE / "state").read_text().strip() == "capture":
                    ready = True
                    print("Camera ready. Open Zoom and select Sheprdr Camera. "
                          "If missing, quit Zoom completely and reopen it.", flush=True)
        finally:
            decoder.terminate()


def stream(control, name, events):
    # Check on each new grant. The device can be recreated between shares.
    if not OUTPUT.is_char_device() or (DEVICE / "name").read_text().strip() != "Sheprdr Camera":
        raise OSError("Set up the Sheprdr Camera loopback device first.")
    status = OUTPUT.stat()
    if status.st_uid != os.geteuid() or status.st_mode & 0o077:
        raise OSError("The virtual camera must be private to your desktop user.")
    subprocess.run(["v4l2-ctl", "-d", str(OUTPUT), "--set-ctrl=timeout=500"], check=True)
    with channel(name) as device:
        fps = start_stream(device)
        print("Starting video. Closing Zoom alone will leave the camera on.", flush=True)
        publish(control, device, fps, events)


def receive(control, events=None):
    expect(control, b"\x02\x03")  # MS-RDPECAM SelectVersionRequest
    control.sendall(b"\x02\x04")
    if events is None:
        print("Share the camera with this desktop from Sheprdr on your Mac.", flush=True)
        if not select.select([control], [], [], 120)[0]:
            raise TimeoutError("No camera shared within two minutes.")
        stream(control, camera_name(control), None)
        return

    # Keep the control channel, never the device or decoder, between grants.
    while events not in select.select([control, events], [], [])[0]:
        name = camera_name(control)
        try:
            stream(control, name, events)
        except (ValueError, OSError, subprocess.CalledProcessError) as error:
            print(f"Sheprdr Camera — {error}. Stop sharing and share again.", file=sys.stderr)
        if events in select.select([control, events], [], [])[0]:
            return
        expect(control, b"\x02\x06" + name + b"\0")


def session():
    # xrdp can leave virtual channel sockets open after an RDP disconnect.
    # Poll the session descriptor alongside them, then register afresh on change.
    api = ctypes.CDLL("/usr/lib/xrdp/libxrdpapi.so.0")
    events, state = ctypes.c_int(), ctypes.c_int()
    if not api.WTSRegisterSessionNotificationEx(None, ctypes.byref(events), 0, None):
        raise OSError("Cannot watch this xrdp session.")
    try:
        # xrdpapi.h: WTSConnectState = 8, WTSConnected = 1.
        if not api.WTSQuerySessionInformationA(None, ctypes.c_uint(-1), 8, ctypes.byref(state), None, None):
            raise OSError("Cannot read the xrdp connection state.")
        if state.value != 1:
            select.select([events.value], [], [])
            return
        # On reconnect xrdp may report a session before dynamic channels are ready.
        # A client with camera support disabled needs a reconnect, not constant retries.
        for delay in (1, 3, 10, 30, None):
            try:
                with channel(b"RDCamera_Device_Enumerator") as control:
                    receive(control, events.value)
                return
            except (OSError, ValueError) as error:
                if delay is None:
                    print(f"Sheprdr Camera — {error}", file=sys.stderr)
                if select.select([events.value], [], [], delay)[0]:
                    return
    finally:
        api.WTSUnRegisterSessionNotificationEx(None, events.value, None)


@contextmanager
def receiver_lock():
    # The menu launcher and the background service share one virtual webcam.
    runtime = Path(os.getenv("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}")
    with (runtime / "sheprdr-camera.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise BlockingIOError("The receiver is already running. Share from the Mac.") from None
        yield


def main():
    if not os.environ.get("DISPLAY") or os.geteuid() == 0:
        raise OSError("Run as your desktop user inside the xrdp session.")
    with receiver_lock():
        if sys.argv[1:] == ["--background"]:
            if not os.environ.get("XRDP_SESSION"):
                raise OSError("Background mode requires an xrdp session.")
            while True:
                session()
        if sys.argv[1:]:
            raise ValueError("Usage: sheprdr-camera [--background]")
        with channel(b"RDCamera_Device_Enumerator") as control:
            receive(control)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"Sheprdr Camera — {error}")
