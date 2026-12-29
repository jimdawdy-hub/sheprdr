"""Exercise the receiver over byte streams, without an xrdp session or webcam."""
import socket
import struct
import sys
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
        return camera.camera_name(self.control)

    def test_only_opens_the_announced_sheprdr_camera(self):
        self.assertEqual(self.announce(b"SheprdrCamera1f"), b"SheprdrCamera1f")
        self.assertEqual(self.mac.recv(20), b"\x02\x04")
        with self.assertRaises(ValueError):
            self.announce(b"OTHER_CHANNEL")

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
            def feed(control, device):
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
