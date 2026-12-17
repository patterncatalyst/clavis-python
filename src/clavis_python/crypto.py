"""Crypto self-test helpers.

Goal: prove at runtime that `cryptography` is linked against the SYSTEM OpenSSL
(the RHEL/UBI libcrypto, which is the module inside the CMVP boundary) and not
against an OpenSSL bundled inside a manylinux wheel.

FIPS rules for this module:
- Hashes used for security (integrity, signatures) are SHA-2 family and say
  usedforsecurity=True explicitly.
- Any non-security hash (cache key, label) passes usedforsecurity=False so a
  FIPS-enabled OpenSSL does not reject it and reviewers can see the intent.
- No MD5 or SHA-1 for security anywhere.
"""

from __future__ import annotations

import datetime
import hashlib
import ssl
from pathlib import Path

from cryptography import x509
from cryptography.hazmat.backends.openssl import backend
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa
from cryptography.x509.oid import NameOID


def loaded_libcrypto_paths() -> list[str]:
    """Return the libcrypto/libssl files mapped into this process (Linux)."""
    paths: set[str] = set()
    try:
        for line in Path("/proc/self/maps").read_text().splitlines():
            parts = line.split()
            if len(parts) >= 6 and ("libcrypto" in parts[5] or "libssl" in parts[5]):
                paths.add(parts[5])
    except OSError:
        pass
    return sorted(paths)


def non_security_fingerprint(data: bytes) -> str:
    """Short label for logs/cache keys. NOT a security control."""
    return hashlib.sha1(data, usedforsecurity=False).hexdigest()[:12]


def selftest() -> dict[str, object]:
    key = rsa.generate_private_key(public_exponent=65537, key_size=3072)
    sig = key.sign(
        b"clavis",
        padding.PKCS1v15(),
        hashes.SHA256(),
    )
    digest = hashlib.sha256(b"clavis", usedforsecurity=True).hexdigest()
    paths = loaded_libcrypto_paths()
    return {
        "cryptography_openssl": backend.openssl_version_text(),
        "ssl_module_openssl": ssl.OPENSSL_VERSION,
        "libcrypto_loaded_from": paths,
        "uses_system_openssl": bool(paths)
        and all(p.startswith(("/usr/lib", "/lib")) for p in paths),
        "rsa_key_bits": key.key_size,
        "rsa_pkcs1v15_sha256_signature_bytes": len(sig),
        "sha256_usedforsecurity_true": digest,
        "non_security_fingerprint_sha1_usedforsecurity_false": non_security_fingerprint(b"clavis"),
        # Observed state only. Whether FIPS is enforced is verified on a FIPS host (r03).
        "openssl_fips_mode_observed": bool(backend._fips_enabled),
    }


def self_signed_cert() -> tuple[bytes, bytes]:
    """Ephemeral ECDSA P-256 self-signed cert for the loopback TLS self-test."""
    key = ec.generate_private_key(ec.SECP256R1())
    name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, "localhost")])
    now = datetime.datetime.now(datetime.UTC)
    cert = (
        x509.CertificateBuilder()
        .subject_name(name)
        .issuer_name(name)
        .public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(now - datetime.timedelta(minutes=1))
        .not_valid_after(now + datetime.timedelta(hours=1))
        .add_extension(x509.SubjectAlternativeName([x509.DNSName("localhost")]), critical=False)
        .sign(key, hashes.SHA256())
    )
    return (
        cert.public_bytes(serialization.Encoding.PEM),
        key.private_bytes(
            serialization.Encoding.PEM,
            serialization.PrivateFormat.PKCS8,
            serialization.NoEncryption(),
        ),
    )
