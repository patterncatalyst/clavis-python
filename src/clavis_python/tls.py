"""Outbound TLS 1.3 self-test.

Default target is an in-process loopback TLS server with an ephemeral
self-signed certificate, so the test needs no network (air-gap safe). Set
TLS_SELFTEST_URL (https://host[:port]/path) to probe a real endpoint, e.g. the
internal registry. TLS_SELFTEST_CA_FILE optionally supplies an internal CA.
The target is environment-only: never taken from the request (no SSRF).
"""

from __future__ import annotations

import os
import socket
import ssl
import tempfile
import threading
from urllib.parse import urlsplit

import httpx

from clavis_python.crypto import self_signed_cert


def _context(ca_file: str | None) -> ssl.SSLContext:
    ctx = ssl.create_default_context(cafile=ca_file)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_3
    return ctx


def _loopback() -> dict[str, object]:
    cert_pem, key_pem = self_signed_cert()
    with tempfile.TemporaryDirectory() as d:
        cert_path, key_path = f"{d}/c.pem", f"{d}/k.pem"
        with open(cert_path, "wb") as f:
            f.write(cert_pem)
        fd = os.open(key_path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        with os.fdopen(fd, "wb") as f:
            f.write(key_pem)
        server_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server_ctx.minimum_version = ssl.TLSVersion.TLSv1_3
        server_ctx.load_cert_chain(cert_path, key_path)
        client_ctx = _context(cert_path)

        with socket.socket() as lsock:
            lsock.bind(("127.0.0.1", 0))
            lsock.listen(1)
            port = lsock.getsockname()[1]

            def serve() -> None:
                conn, _ = lsock.accept()
                with server_ctx.wrap_socket(conn, server_side=True) as tls:
                    tls.recv(1)

            t = threading.Thread(target=serve, daemon=True)
            t.start()
            with (
                socket.create_connection(("127.0.0.1", port), timeout=5) as raw,
                client_ctx.wrap_socket(raw, server_hostname="localhost") as tls,
            ):
                result = _describe(tls, "loopback")
                tls.send(b"x")
            t.join(timeout=5)
            return result


def _describe(tls: ssl.SSLSocket, target: str) -> dict[str, object]:
    name, proto, bits = tls.cipher()
    return {
        "target": target,
        "negotiated_protocol": tls.version(),
        "cipher": name,
        "cipher_protocol": proto,
        "cipher_bits": bits,
        "openssl": ssl.OPENSSL_VERSION,
    }


def _remote(url: str, ca_file: str | None) -> dict[str, object]:
    parts = urlsplit(url)
    if parts.scheme != "https" or not parts.hostname:
        raise ValueError("TLS_SELFTEST_URL must be an https URL")
    ctx = _context(ca_file)
    with httpx.Client(verify=ctx, timeout=5.0) as client:
        resp = client.get(url)
        stream = resp.extensions["network_stream"]
        tls = stream.get_extra_info("ssl_object")
        name, proto, bits = tls.cipher()
        return {
            "target": f"{parts.hostname}:{parts.port or 443}",
            "http_status": resp.status_code,
            "negotiated_protocol": tls.version(),
            "cipher": name,
            "cipher_protocol": proto,
            "cipher_bits": bits,
            "openssl": ssl.OPENSSL_VERSION,
        }


def selftest() -> dict[str, object]:
    url = os.environ.get("TLS_SELFTEST_URL")
    if url:
        return _remote(url, os.environ.get("TLS_SELFTEST_CA_FILE"))
    return _loopback()
