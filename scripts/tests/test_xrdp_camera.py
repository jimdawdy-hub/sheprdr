"""Exercise the receiver over byte streams, without an xrdp session or webcam."""
import socket
import struct
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import xrdp_camera as camera


class ReceiverTests(unittest.TestCase):
    def setUp(self):
        self.control, self.mac = socket.socketpair()
        self.device, self.stream = socket.socketpair()
        for channel in (self.control, self.mac, self.device, self.stream):
            self.addCleanup(channel.close)
            channel.settimeout(1)

    def announce(self, name):
        label = "Sheprdr Camera\0".encode("utf-16le")
        self.mac.sendall(b"\x02\x03\x02\x05" + label + name + b"\0")
        with patch.object(camera, "stream") as stream, patch("builtins.print"):
            camera.receive(self.control)
            return stream.call_args.args[1]

    def test_only_opens_the_announced_sheprdr_camera(self):
        self.assertEqual(self.announce(b"SheprdrCamera1f"), b"SheprdrCamera1f")
        self.assertEqual(self.mac.recv(20), b"\x02\x04")
        with self.assertRaises(ValueError):
            self.announce(b"OTHER_CHANNEL")

    def test_background_waits_for_two_grants_on_one_connection(self):
        label = "Sheprdr Camera\0".encode("utf-16le")
        self.mac.sendall(b"\x02\x03\x02\x05" + label + b"SheprdrCamera1\0"
                         b"\x02\x06SheprdrCamera1\0\x02\x05" + label + b"SheprdrCamera2\0")
        self.mac.shutdown(socket.SHUT_WR)
        events, change = socket.socketpair()
        with events, change, patch.object(camera, "stream") as stream:
            def share(control, name, watcher):
                self.assertIs(watcher, events)
                if name == b"SheprdrCamera2":
                    change.sendall(b"x")

            stream.side_effect = share
            camera.receive(self.control, events)
            self.assertEqual([args.args[1] for args in stream.call_args_list],
                             [b"SheprdrCamera1", b"SheprdrCamera2"])
            self.assertEqual(self.mac.recv(2), b"\x02\x04")

    def test_background_wait_has_no_two_minute_deadline(self):
        self.mac.sendall(b"\x02\x03")
        events, change = socket.socketpair()
        with events, change, patch.object(camera.select, "select", return_value=([events], [], [])) as wait:
            camera.receive(self.control, events)
            wait.assert_called_once_with([self.control, events], [], [])

    def test_background_wont_reuse_a_device_that_became_public(self):
        with (patch.object(Path, "is_char_device", return_value=True),
              patch.object(Path, "read_text", return_value="Sheprdr Camera\n"),
              patch.object(Path, "stat") as stat, patch.object(camera, "channel") as opened,
              patch.object(camera.subprocess, "run") as configure):
            stat.return_value.st_uid = camera.os.geteuid()
            stat.return_value.st_mode = 0o660
            with self.assertRaisesRegex(OSError, "private"):
                camera.stream(self.control, b"SheprdrCamera1", None)
            configure.assert_not_called()
            opened.assert_not_called()

    def test_session_change_stops_pictures_even_without_channel_close(self):
        events, change = socket.socketpair()
        with events, change:
            change.sendall(b"x")
            self.assertIsNone(next(camera.pictures(self.control, self.device, events), None))
            self.assertFalse(camera.select.select([self.stream], [], [], 0)[0])

    def test_background_arms_without_touching_the_camera_before_a_share(self):
        with (patch.object(sys, "argv", ["sheprdr-camera", "--background"]),
              patch.dict(camera.os.environ, DISPLAY=":18", XRDP_SESSION="1"),
              patch.object(camera.os, "geteuid", return_value=1000),
              patch.object(Path, "is_char_device", return_value=False) as access,
              patch.object(camera, "session", side_effect=KeyboardInterrupt),
              patch.object(camera, "receiver_lock")):
            with self.assertRaises(KeyboardInterrupt):
                camera.main()
            access.assert_not_called()

    def test_background_is_quiet_while_disconnected(self):
        events, change = socket.socketpair()
        with (events, change, patch.object(camera, "channel") as opened,
              patch.object(camera.ctypes, "CDLL") as api):
            def register(server, fd, flags, error):
                fd._obj.value = events.fileno()
                return 1

            api.return_value.WTSRegisterSessionNotificationEx.side_effect = register
            change.sendall(b"x")
            camera.session()
            opened.assert_not_called()
            api.return_value.WTSUnRegisterSessionNotificationEx.assert_called_once()

    def test_slow_reconnect_retries_then_sleeps_until_a_session_change(self):
        def connected(server, session, info, state, size, error):
            state._obj.value = 1
            return 1

        with (patch.object(camera.ctypes, "CDLL") as api,
              patch.object(camera, "channel", side_effect=OSError) as opened,
              patch.object(camera.select, "select") as wait, patch("builtins.print")):
            api.return_value.WTSQuerySessionInformationA.side_effect = connected
            wait.side_effect = lambda fds, w, x, delay: (fds if delay is None else [], [], [])
            camera.session()
            self.assertEqual([call.args[3] for call in wait.call_args_list], [1, 3, 10, 30, None])
            self.assertEqual(opened.call_count, 5)

            opened.reset_mock()
            wait.side_effect = lambda fds, w, x, delay: (fds, [], [])
            camera.session()
            opened.assert_called_once()

    def test_duplicate_receiver_cannot_open_the_camera(self):
        with tempfile.TemporaryDirectory() as directory, patch.dict(camera.os.environ, XDG_RUNTIME_DIR=directory):
            with camera.receiver_lock():
                with self.assertRaises(BlockingIOError):
                    with camera.receiver_lock():
                        self.fail("two receivers")
            with camera.receiver_lock():
                pass

    def test_installed_service_follows_the_remote_desktop(self):
        unit = (Path(camera.__file__).parent / "sheprdr-camera.service").read_text()
        self.assertIn("ExecStart=%h/.local/bin/sheprdr-camera --background", unit)
        self.assertIn("ConditionEnvironment=XRDP_SESSION", unit)
        self.assertIn("PartOf=graphical-session.target", unit)
        self.assertIn("WantedBy=graphical-session.target", unit)

    def test_start_uses_the_announced_h264_format(self):
        for width, height, fps in [(640, 360, 15), (1280, 720, 30), (1920, 1080, 30)]:
            description = struct.pack("<B6IB", 1, width, height, fps, 1, 1, 1, 1)
            self.stream.sendall(b"\x02\x01\x02\x0c" + description + b"\x02\x01")
            self.assertEqual(camera.start_stream(self.device), fps)
            self.assertEqual(self.stream.recv(100), b"\x02\x07\x02\x0b\0\x02\x0f\0" + description)

    def test_unsupported_format_does_not_start_a_stream(self):
        self.stream.sendall(b"\x02\x01\x02\x0c" + bytes(26))
        with self.assertRaises(ValueError):
            camera.start_stream(self.device)
        self.assertEqual(self.stream.recv(100), b"\x02\x07\x02\x0b\0")

    def test_fragmented_samples_keep_the_picture_intact_and_stop_on_removal(self):
        header = b"\x02\x12\0"
        nal = b"\0\0\0\x01"
        picture = nal + b"\x67" + b"a" * 150000 + nal + b"\x68b" + nal + b"\x65c"
        self.stream.sendall(header + picture + header + nal + b"\x41d")
        frames = camera.pictures(self.control, self.device)
        self.assertEqual(next(frames), picture)
        self.assertEqual(self.stream.recv(100), b"\x02\x11\0" * 2)
        self.mac.sendall(b"\x02\x06SheprdrCamera1\0")
        self.assertIsNone(next(frames, None))

    def test_invalid_sample_header_is_never_sent_to_the_decoder(self):
        self.stream.sendall(b"\x02\x13\0\x01\0\0\0")
        with self.assertRaises(ValueError):
            next(camera.pictures(self.control, self.device))

    def test_removal_before_the_first_picture_does_not_wait_for_video(self):
        self.mac.sendall(b"\x02\x06SheprdrCamera1\0")
        self.assertIsNone(next(camera.pictures(self.control, self.device), None))

    def test_disconnect_drops_partial_video(self):
        self.stream.sendall(b"\x02\x12\0\0\0\0\x01\x65abc")
        self.stream.shutdown(socket.SHUT_WR)
        self.assertIsNone(next(camera.pictures(self.control, self.device), None))

    def test_wait_for_virtual_camera_before_telling_user_to_open_zoom(self):
        with (patch.object(camera.subprocess, "Popen"),
              patch.object(Path, "read_text", side_effect=["output\n", "capture\n"]),
              patch("builtins.print") as message):
            def feed(control, device, events):
                yield b"first"
                message.assert_not_called()
                yield b"second"
                message.assert_called_once()
                self.assertIn("Zoom", message.call_args.args[0])
                yield b"third"

            with patch.object(camera, "pictures", feed):
                camera.publish(self.control, self.device, 30)
            message.assert_called_once()


if __name__ == "__main__":
    unittest.main()
