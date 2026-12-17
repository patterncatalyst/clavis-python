#!/bin/bash
# Local verification: build, run, and probe the self-test endpoints.
# Online build is allowed here (local verification only).
set -euo pipefail
cd "$(dirname "$0")/.."

IMAGE=clavis-python:dev
podman build -f Containerfile -t "$IMAGE" . 2>&1 | tee /tmp/clavis-build.log
grep -E "Compiling (openssl-sys|cryptography-rust)" /tmp/clavis-build.log \
  || { echo "FAIL: no Rust compile of cryptography in the build log (wheel used?)" >&2; exit 1; }

cid="$(podman run -d --rm -p 18080:8080 "$IMAGE")"
trap 'podman stop "$cid" >/dev/null' EXIT
for _ in $(seq 1 30); do
  curl -sf http://127.0.0.1:18080/health >/dev/null && break
  sleep 1
done
curl -sf http://127.0.0.1:18080/crypto-selftest
echo
curl -sf http://127.0.0.1:18080/tls-selftest
echo
