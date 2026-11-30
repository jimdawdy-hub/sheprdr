"""Exercise the native trust decision before the RDP client sends any application data."""

import hashlib
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile


def check_handshake(listener, context, client, fingerprint, mode):
    port = listener.getsockname()[1]
    with subprocess.Popen([client, str(port), fingerprint, mode], stdin=subprocess.PIPE) as process:
        with listener.accept()[0] as connection:
            connection.settimeout(5)
            with connection.makefile("rb") as request:
                header = request.read(4)
                assert header[:2] == b"\x03\x00"
                request.read(int.from_bytes(header[2:], "big") - 4)
            # X.224 confirms the TLS transport requested by the client.
            connection.sendall(bytes.fromhex("030000130ed000000000000200080001000000"))
            try:
                with context.wrap_socket(connection, server_side=True) as secure:
                    application_data = secure.recv(1024)
            except (ssl.SSLError, ConnectionResetError):
                application_data = b""
            assert bool(application_data) == (mode == "trusted"), mode
            if mode == "trusted":
                process.stdin.write(b"Y")
                process.stdin.flush()
        assert process.wait(timeout=6) == 0, mode


if __name__ == "__main__":
    client, openssl = sys.argv[1:]
    with tempfile.TemporaryDirectory() as directory, socket.socket() as listener:
        cert, key = [Path(directory) / name for name in ("guest.pem", "key.pem")]
        subprocess.run([openssl, "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-days", "1", "-subj", "/CN=guest", "-keyout", key, "-out", cert],
                       check=True, stderr=subprocess.DEVNULL)
        fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(cert, key)
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(5)
        for mode in ("first", "trusted", "changed"):
            check_handshake(listener, context, client, fingerprint, mode)
