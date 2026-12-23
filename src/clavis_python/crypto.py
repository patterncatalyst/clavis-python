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
import struct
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


# Bounds for hostile input: the parser reads at most this much, keeps at most
# this many DT_NEEDED entries, and reads each name only this far.
MAX_ELF_BYTES = 64 << 20
MAX_NEEDED = 256
MAX_NAME = 256


def elf_needed(path: str) -> list[str]:
    """Return the DT_NEEDED shared libraries of a 64-bit little-endian ELF file.

    A wheel that links OpenSSL statically needs no libcrypto; a build against
    the system OpenSSL lists libcrypto.so.3. Returns [] for anything else,
    including a missing, truncated or malformed file; it never raises.
    """
    try:
        with Path(path).open("rb") as f:
            data = f.read(MAX_ELF_BYTES + 1)
    except OSError:
        return []
    if len(data) > MAX_ELF_BYTES:
        return []  # larger than any extension this checks: no evidence
    if data[:6] != b"\x7fELF\x02\x01":  # ELF magic, 64-bit, little-endian
        return []  # includes big-endian (s390x): no evidence, so the check fails safe
    try:
        return _dt_needed(data)
    except struct.error, IndexError, ValueError, OverflowError:
        return []  # truncated or malformed, or an offset past 2**63: no evidence


def _dt_needed(data: bytes) -> list[str]:
    """Read DT_NEEDED through the program headers.

    The dynamic loader uses program headers, so they are present in every
    loadable shared object, even one stripped of its section headers.
    """
    (phoff,) = struct.unpack_from("<Q", data, 0x20)
    phentsize, phnum = struct.unpack_from("<HH", data, 0x36)
    segments = [struct.unpack_from("<IIQQQQQQ", data, phoff + i * phentsize) for i in range(phnum)]
    loads = [(s[3], s[2], s[5]) for s in segments if s[0] == 1]  # PT_LOAD: vaddr, offset, filesz
    dynamic = next((s for s in segments if s[0] == 2), None)  # PT_DYNAMIC
    if dynamic is None:
        return []  # statically linked: needs nothing

    def file_offset(vaddr: int) -> int:
        for start, offset, size in loads:
            if start <= vaddr < start + size:
                return vaddr - start + offset
        raise ValueError("address outside every PT_LOAD segment")

    names: list[int] = []
    strtab = None
    for pos in range(dynamic[2], dynamic[2] + dynamic[5], 16):
        tag, val = struct.unpack_from("<qQ", data, pos)
        if tag == 0:  # DT_NULL
            break
        if tag == 1:  # DT_NEEDED: offset into the string table
            if len(names) == MAX_NEEDED:
                raise ValueError("too many DT_NEEDED entries")
            names.append(val)
        elif tag == 5:  # DT_STRTAB: virtual address of the string table
            strtab = file_offset(val)
    if strtab is None:
        return []
    needed = []
    for name in names:
        start = strtab + name
        end = data.index(b"\0", start, start + MAX_NAME)  # ValueError if longer
        needed.append(data[start:end].decode())
    return needed


def is_system_openssl(paths: list[str], needed: list[str], crypto_ver: str, ssl_ver: str) -> bool:
    """True when cryptography provably uses the system OpenSSL.

    The stdlib ssl module always maps the system libcrypto, so the mapped
    paths alone cannot tell a wheel from a source build. The extension must
    itself link libcrypto dynamically, and both OpenSSL versions must agree.
    This checks how the image was built; it is no defence against a malicious
    wheel, which can list libcrypto.so.3 and still carry its own OpenSSL.
    """
    return (
        bool(paths)
        and all(p.startswith(("/usr/lib", "/lib")) for p in paths)
        and any(n.startswith("libcrypto.so") for n in needed)
        and crypto_ver == ssl_ver
    )


def cryptography_extension() -> str:
    """Path of cryptography's compiled Rust extension, or "" if it cannot be found.

    _rust is a private module; if a later release moves it, the self-test
    reports no link evidence instead of failing.
    """
    try:
        from cryptography.hazmat.bindings import _rust

        return _rust.__file__ or ""
    except ImportError, AttributeError:
        return ""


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
    needed = elf_needed(cryptography_extension())
    return {
        "cryptography_openssl": backend.openssl_version_text(),
        "ssl_module_openssl": ssl.OPENSSL_VERSION,
        "libcrypto_loaded_from": paths,
        "cryptography_links": sorted(n for n in needed if n.startswith(("libcrypto", "libssl"))),
        "uses_system_openssl": is_system_openssl(
            paths, needed, backend.openssl_version_text(), ssl.OPENSSL_VERSION
        ),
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
