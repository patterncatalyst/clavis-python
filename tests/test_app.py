import struct
import sys

import pytest
from fastapi.testclient import TestClient

from clavis_python import crypto
from clavis_python.crypto import is_system_openssl
from clavis_python.main import app

client = TestClient(app)


def test_health() -> None:
    assert client.get("/health").json() == {"status": "ok"}


def test_crypto_selftest() -> None:
    body = client.get("/crypto-selftest").json()
    assert "OpenSSL" in body["cryptography_openssl"]
    assert len(body["sha256_usedforsecurity_true"]) == 64


def test_tls_selftest_is_tls13() -> None:
    body = client.get("/tls-selftest").json()
    assert body["negotiated_protocol"] == "TLSv1.3"


SYS = ["/usr/lib64/libcrypto.so.3.5.10", "/usr/lib64/libssl.so.3.5.10"]
V = "OpenSSL 3.5.10 1 Dec 2026"


def test_is_system_openssl_accepts_a_source_build() -> None:
    assert is_system_openssl(SYS, ["libssl.so.3", "libcrypto.so.3", "libc.so.6"], V, V)


def test_is_system_openssl_rejects_a_wheel() -> None:
    # What a manylinux wheel looks like next to the stdlib ssl module:
    # system libs are mapped, but the extension links none and the versions differ.
    assert not is_system_openssl(SYS, ["libgcc_s.so.1", "libc.so.6"], "OpenSSL 4.1.1 1 Dec 2026", V)
    assert not is_system_openssl(SYS, ["libgcc_s.so.1", "libc.so.6"], V, V)
    assert not is_system_openssl(SYS, ["libcrypto.so.3"], "OpenSSL 4.1.1 1 Dec 2026", V)


def test_is_system_openssl_rejects_unmapped_or_foreign_paths() -> None:
    assert not is_system_openssl([], ["libcrypto.so.3"], V, V)
    assert not is_system_openssl(["/opt/x/libcrypto.so.3"], ["libcrypto.so.3"], V, V)


def make_elf(needed: list[str], base: int = 0x1000) -> bytes:
    """A minimal 64-bit shared object: two program headers, no section headers.

    The string table and dynamic section live inside one PT_LOAD mapped at
    `base`, so the parser has to translate DT_STRTAB from an address to a file
    offset, as it does for a real library.
    """
    strtab = b"\0" + b"".join(n.encode() + b"\0" for n in needed)
    str_off = 64 + 2 * 56
    dyn_off = (str_off + len(strtab) + 7) & ~7
    entries, pos = [], 1
    for n in needed:
        entries.append((1, pos))  # DT_NEEDED
        pos += len(n) + 1
    entries += [(5, base + str_off), (0, 0)]  # DT_STRTAB, DT_NULL
    dyn = b"".join(struct.pack("<qQ", t, v) for t, v in entries)
    size = dyn_off + len(dyn)
    header = struct.pack(
        "<16sHHIQQQIHHHHHH",
        b"\x7fELF\x02\x01\x01",
        3,
        62,
        1,
        0,
        64,
        0,
        0,
        64,
        56,
        2,
        64,
        0,
        0,
    )  # ET_DYN, x86-64, e_phoff=64, e_shoff=0, e_phnum=2, e_shnum=0
    load = struct.pack("<IIQQQQQQ", 1, 5, 0, base, base, size, size, 0x1000)
    dynamic = struct.pack(
        "<IIQQQQQQ", 2, 6, dyn_off, base + dyn_off, base + dyn_off, len(dyn), len(dyn), 8
    )
    body = header + load + dynamic + strtab
    return body + b"\0" * (dyn_off - len(body)) + dyn


def test_elf_needed_reads_a_source_build_link(tmp_path) -> None:
    so = tmp_path / "_rust.abi3.so"
    so.write_bytes(make_elf(["libssl.so.3", "libcrypto.so.3", "libc.so.6"]))
    assert crypto.elf_needed(str(so)) == ["libssl.so.3", "libcrypto.so.3", "libc.so.6"]


@pytest.mark.skipif(not sys.platform.startswith("linux"), reason="ELF only")
def test_elf_needed_reads_the_real_extension() -> None:
    # Real toolchain output, not only the fixture: every manylinux or
    # musllinux extension links the platform C library dynamically.
    needed = crypto.elf_needed(crypto.cryptography_extension())
    assert any(n.startswith(("libc.so", "libc.musl")) for n in needed)


def test_elf_needed_returns_nothing_for_non_elf_input(tmp_path) -> None:
    for name, data in [
        ("text", b"not an elf file"),
        ("magic", b"\x7fELF"),
        ("class", b"\x7fELF\x02"),
    ]:
        f = tmp_path / name
        f.write_bytes(data)
        assert crypto.elf_needed(str(f)) == []
    assert crypto.elf_needed(str(tmp_path / "missing.so")) == []
    assert crypto.elf_needed("") == []


def test_elf_needed_never_raises_on_a_truncated_or_corrupt_file(tmp_path) -> None:
    good = make_elf(["libcrypto.so.3"])
    f = tmp_path / "cut.so"
    for n in range(len(good)):
        f.write_bytes(good[:n])
        assert crypto.elf_needed(str(f)) in ([], ["libcrypto.so.3"])
    # DT_STRTAB pointing outside every PT_LOAD segment
    f.write_bytes(
        make_elf(["libcrypto.so.3"], base=0x1000).replace(
            struct.pack("<qQ", 5, 0x1000 + 176), struct.pack("<qQ", 5, 0x9999999)
        )
    )
    assert crypto.elf_needed(str(f)) == []


def test_elf_needed_never_raises_on_an_offset_past_2_63(tmp_path) -> None:
    f = tmp_path / "far.so"
    good = bytearray(make_elf(["libcrypto.so.3"]))
    far_headers = good.copy()
    struct.pack_into("<Q", far_headers, 0x20, 2**63)  # e_phoff
    f.write_bytes(bytes(far_headers))
    assert crypto.elf_needed(str(f)) == []
    far_dynamic = good.copy()
    ph = next(64 + i * 56 for i in range(2) if struct.unpack_from("<I", good, 64 + i * 56)[0] == 2)
    struct.pack_into("<Q", far_dynamic, ph + 8, 2**64 - 1)  # PT_DYNAMIC p_offset
    f.write_bytes(bytes(far_dynamic))
    assert crypto.elf_needed(str(f)) == []


def test_cryptography_extension_survives_a_moved_module(monkeypatch) -> None:
    monkeypatch.setitem(sys.modules, "cryptography.hazmat.bindings._rust", None)
    monkeypatch.delattr("cryptography.hazmat.bindings._rust", raising=False)
    assert crypto.cryptography_extension() == ""


def test_elf_needed_caps_the_number_of_entries(tmp_path) -> None:
    f = tmp_path / "many.so"
    f.write_bytes(make_elf(["a"] * (crypto.MAX_NEEDED + 1)))
    assert crypto.elf_needed(str(f)) == []
    f.write_bytes(make_elf(["a"] * crypto.MAX_NEEDED))
    assert crypto.elf_needed(str(f)) == ["a"] * crypto.MAX_NEEDED


def test_elf_needed_caps_the_name_length(tmp_path) -> None:
    # A name with no NUL nearby: without the cap every entry rescans the run,
    # which is quadratic in the file size.
    f = tmp_path / "long.so"
    f.write_bytes(make_elf(["x" * crypto.MAX_NAME]))
    assert crypto.elf_needed(str(f)) == []
    f.write_bytes(make_elf(["x" * (crypto.MAX_NAME - 1)]))
    assert crypto.elf_needed(str(f)) == ["x" * (crypto.MAX_NAME - 1)]


def test_elf_needed_refuses_an_oversized_file(tmp_path, monkeypatch) -> None:
    # A valid ELF followed by padding: the prefix alone would parse.
    good = make_elf(["libcrypto.so.3"])
    monkeypatch.setattr(crypto, "MAX_ELF_BYTES", len(good) + 16)
    f = tmp_path / "big.so"
    f.write_bytes(good + b"\0" * 64)
    assert crypto.elf_needed(str(f)) == []
    f.write_bytes(good)
    assert crypto.elf_needed(str(f)) == ["libcrypto.so.3"]
