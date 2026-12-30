"""Exercise the native trust decision before the RDP client sends any application data."""

import hashlib
from pathlib import Path
import socket
import ssl
import subprocess
import sys
import tempfile

# Leave time for the client to report its 20-second deadline before the peer gives up.
PEER_TIMEOUT = 25


def check_client_setup(secure, first_byte):
    # Inspect MCS Connect Initial, before the server sends a login challenge.
    with secure.makefile("rb") as request:
        header = first_byte + request.read(3)
        assert header[:2] == b"\x03\x00"
        packet = request.read(int.from_bytes(header[2:], "big") - 4)
    # Client-to-server H.221 key, two-byte PER length, then TS_UD_CS_CORE.
    core = packet.index(b"Duca") + 6
    assert packet[core:core + 2] == b"\x01\xc0"
    flags = int.from_bytes(packet[core + 144:core + 146], "little")
    assert flags & 0x0002  # RNS_UD_CS_WANT_32BPP_SESSION
    assert flags & 0x0100 and b"drdynvc\0" in packet  # Graphics pipeline transport
    assert flags & 0x0001  # RNS_UD_CS_SUPPORT_ERRINFO_PDU
    # TS_UD_CS_CLUSTER advertises the secure redirection path for remote login brokers.
    cluster = packet.index(b"\x04\xc0\x0c\x00", core)
    flags = int.from_bytes(packet[cluster + 4:cluster + 8], "little")
    assert flags & 1 and (flags >> 2) & 0xf == 5  # REDIRECTION_SUPPORTED, REDIRECTION_VERSION6


def check_handshake(listener, context, client, fingerprint, mode, protocol):
    port = listener.getsockname()[1]
    command = [client, str(port), fingerprint, mode, protocol]
    with subprocess.Popen(command, stdin=subprocess.PIPE) as process:
        with listener.accept()[0] as connection:
            connection.settimeout(PEER_TIMEOUT)
            with connection.makefile("rb") as request:
                header = request.read(4)
                assert header[:2] == b"\x03\x00"
                packet = request.read(int.from_bytes(header[2:], "big") - 4)
                # Offer exactly TLS and standard NLA, as in DiscoveryRDPProbe.
                assert packet[-8] == 1 and packet[-6:-4] == b"\x08\x00"
                assert int.from_bytes(packet[-4:], "little") == 3
            selected = 2 if protocol == "nla" else 1
            connection.sendall(bytes.fromhex("030000130ed0000000000002000800") +
                               selected.to_bytes(4, "little"))
            try:
                with context.wrap_socket(connection, server_side=True) as secure:
                    # Only inspect the message type for NLA. Never issue an authentication challenge.
                    application_data = secure.recv(1)
                    if mode == "trusted" and protocol == "tls":
                        check_client_setup(secure, application_data)
            except (ssl.SSLError, ConnectionResetError):
                application_data = b""
            if mode == "missing":
                # FreeRDP can send a TPKT disconnect, but must never initiate CredSSP.
                assert application_data in (b"", b"\x03"), application_data
            else:
                assert bool(application_data) == (mode == "trusted"), mode
            if mode == "trusted":
                # A CredSSP TSRequest begins with an ASN.1 SEQUENCE. TLS-only RDP starts with TPKT.
                assert application_data == (b"\x30" if protocol == "nla" else b"\x03")
                process.stdin.write(b"Y")
                process.stdin.flush()
        assert process.wait(timeout=PEER_TIMEOUT) == 0, mode


if __name__ == "__main__":
    client, openssl = sys.argv[1:]
    with tempfile.TemporaryDirectory() as directory, socket.socket() as listener:
        cert, key = [Path(directory) / name for name in ("guest.pem", "key.pem")]
        subprocess.run([openssl, "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-days", "1", "-subj", "/CN=guest", "-keyout", key, "-out", cert],
                       check=True, stderr=subprocess.DEVNULL)
        fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert.read_text())).hexdigest()
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.minimum_version = ssl.TLSVersion.TLSv1_2
        context.load_cert_chain(cert, key)
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        listener.settimeout(PEER_TIMEOUT)
        for protocol in ("tls", "nla"):
            for mode in ("first", "trusted", "changed"):
                check_handshake(listener, context, client, fingerprint, mode, protocol)
        check_handshake(listener, context, client, fingerprint, "missing", "nla")
