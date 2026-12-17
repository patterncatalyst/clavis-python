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
