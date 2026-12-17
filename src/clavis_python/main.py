"""clavis-python FastAPI app. Run under `opentelemetry-instrument` (see Containerfile)."""

from __future__ import annotations

from fastapi import FastAPI, HTTPException
from opentelemetry import trace

from clavis_python import crypto, tls

app = FastAPI(title="clavis-python", version="0.1.0")
_tracer = trace.get_tracer(__name__)


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok"}


@app.get("/crypto-selftest")
def crypto_selftest() -> dict[str, object]:
    with _tracer.start_as_current_span("crypto.selftest"):
        return crypto.selftest()


@app.get("/tls-selftest")
def tls_selftest() -> dict[str, object]:
    with _tracer.start_as_current_span("tls.selftest"):
        try:
            return tls.selftest()
        except (OSError, ValueError) as exc:
            raise HTTPException(status_code=502, detail=type(exc).__name__) from exc
