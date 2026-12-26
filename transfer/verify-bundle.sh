#!/bin/bash
# STUB (the bundle tooling is not built yet): verify a transfer bundle on ingest.
# Checks a detached signature over SHA256SUMS, then every checksum.
#
# Usage: transfer/verify-bundle.sh [--dry-run] <bundle-dir> <trusted-public-key.pem>
#
# Bundle layout: <bundle-dir>/SHA256SUMS, SHA256SUMS.sig, and the files listed.
# Signature: openssl dgst -sha256 -sign <low-side key> -out SHA256SUMS.sig SHA256SUMS
set -euo pipefail

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
  shift
fi
if [[ $# -ne 2 ]]; then
  echo "usage: $0 [--dry-run] <bundle-dir> <trusted-public-key.pem>" >&2
  exit 2
fi
BUNDLE="$1"
PUBKEY="$2"

for tool in openssl sha256sum; do
  command -v "$tool" >/dev/null || { echo "ERROR: $tool not found" >&2; exit 1; }
done
[[ -d "$BUNDLE" ]] || { echo "ERROR: no such bundle dir: $BUNDLE" >&2; exit 1; }
[[ -r "$PUBKEY" ]] || { echo "ERROR: cannot read public key: $PUBKEY" >&2; exit 1; }

if [[ "$DRY_RUN" == true ]]; then
  echo "[dry-run] would verify $BUNDLE/SHA256SUMS.sig with $PUBKEY"
  echo "[dry-run] would run sha256sum --check --strict $BUNDLE/SHA256SUMS"
  exit 0
fi

echo "Verifying signature over SHA256SUMS ..."
openssl dgst -sha256 -verify "$PUBKEY" -signature "$BUNDLE/SHA256SUMS.sig" "$BUNDLE/SHA256SUMS"

echo "Verifying checksums ..."
(cd "$BUNDLE" && sha256sum --check --strict SHA256SUMS)

echo "Bundle verified. Load into the internal mirrors."
