from fastapi.testclient import TestClient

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


def test_elf_needed_reads_dynamic_section(tmp_path) -> None:
    import os
    import sys

    import pytest

    from clavis_python import crypto

    if not sys.platform.startswith("linux"):
        pytest.skip("ELF only")
    assert any(n.startswith("libc.so") for n in crypto.elf_needed(os.path.realpath(sys.executable)))
    not_elf = tmp_path / "x.so"
    not_elf.write_bytes(b"not an elf file")
    assert crypto.elf_needed(str(not_elf)) == []
    assert crypto.elf_needed(str(tmp_path / "missing.so")) == []


SYS = ["/usr/lib64/libcrypto.so.3.5.10", "/usr/lib64/libssl.so.3.5.10"]
V = "OpenSSL 3.5.10 1 Dec 2026"


def test_is_system_openssl_accepts_a_source_build() -> None:
    from clavis_python.crypto import is_system_openssl

    assert is_system_openssl(SYS, ["libssl.so.3", "libcrypto.so.3", "libc.so.6"], V, V)


def test_is_system_openssl_rejects_a_wheel() -> None:
    from clavis_python.crypto import is_system_openssl

    # What a manylinux wheel looks like next to the stdlib ssl module:
    # system libs are mapped, but the extension links none and the versions differ.
    assert not is_system_openssl(SYS, ["libgcc_s.so.1", "libc.so.6"], "OpenSSL 4.1.1 1 Dec 2026", V)
    assert not is_system_openssl(SYS, ["libgcc_s.so.1", "libc.so.6"], V, V)
    assert not is_system_openssl(SYS, ["libcrypto.so.3"], "OpenSSL 4.1.1 1 Dec 2026", V)


def test_is_system_openssl_rejects_unmapped_or_foreign_paths() -> None:
    from clavis_python.crypto import is_system_openssl

    assert not is_system_openssl([], ["libcrypto.so.3"], V, V)
    assert not is_system_openssl(["/opt/x/libcrypto.so.3"], ["libcrypto.so.3"], V, V)


def test_elf_needed_survives_a_truncated_file(tmp_path) -> None:
    import os
    import pathlib
    import sys

    from clavis_python import crypto

    exe = pathlib.Path(os.path.realpath(sys.executable)).read_bytes()
    cut = tmp_path / "cut.so"
    cut.write_bytes(exe[:200])
    assert crypto.elf_needed(str(cut)) == []
