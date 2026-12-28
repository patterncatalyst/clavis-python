#!/usr/bin/env bash
# Verify a transfer bundle on ingest. Any failure rejects the whole bundle.
#
#   1. The signature over SHA256SUMS verifies with the pre-trusted public key.
#   2. Every SHA256SUMS line is a plain relative path: no "..", no leading "/",
#      no duplicates.
#   3. The bundle holds exactly the listed files: no extra file, no symlink,
#      device or other special file anywhere in it.
#   4. Every listed file matches its checksum.
#   5. bundle.json names the key that signed it (key_id, the SHA-256 of the
#      public key in DER form), so a rotated-out key is easy to spot.
#
# Usage: transfer/verify-bundle.sh [--dry-run] <bundle-dir> <trusted-public-key.pem>
# Signature: openssl dgst -sha256 -sign <low-side key> -out SHA256SUMS.sig SHA256SUMS
set -euo pipefail
export LC_ALL=C  # byte ranges in the path checks

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
  shift
fi
if [[ $# -ne 2 ]]; then
  echo "usage: $0 [--dry-run] <bundle-dir> <trusted-public-key.pem>" >&2
  exit 2
fi
BUNDLE=$1
PUBKEY=$2

reject() { echo "REJECTED: $*" >&2; exit 1; }

command -v openssl >/dev/null || { echo "ERROR: openssl not found" >&2; exit 1; }
if command -v sha256sum >/dev/null; then
  sumcheck() { sha256sum --check --strict --quiet SHA256SUMS; }
  shasum256() { sha256sum | cut -c1-64; }
elif command -v shasum >/dev/null; then
  sumcheck() { shasum -a 256 --check --strict --quiet SHA256SUMS; }
  shasum256() { shasum -a 256 | cut -c1-64; }
else
  echo "ERROR: sha256sum or shasum required" >&2; exit 1
fi
[[ -d "$BUNDLE" ]] || { echo "ERROR: no such bundle dir: $BUNDLE" >&2; exit 1; }
[[ -f "$PUBKEY" && -r "$PUBKEY" ]] || { echo "ERROR: cannot read public key: $PUBKEY" >&2; exit 1; }
# Resolve the key before entering the bundle: a relative path would otherwise
# name a file the bundle itself supplies.
PUBKEY="$(cd "$(dirname "$PUBKEY")" && pwd -P)/$(basename "$PUBKEY")"

if [[ "$DRY_RUN" == true ]]; then
  echo "[dry-run] would verify $BUNDLE/SHA256SUMS.sig with $PUBKEY"
  echo "[dry-run] would check paths, completeness and every checksum in $BUNDLE/SHA256SUMS"
  exit 0
fi

cd "$BUNDLE"
[[ -f SHA256SUMS && ! -L SHA256SUMS ]] || reject "SHA256SUMS missing"
[[ -f SHA256SUMS.sig && ! -L SHA256SUMS.sig ]] || reject "SHA256SUMS.sig missing"

echo "Verifying signature over SHA256SUMS ..."
openssl dgst -sha256 -verify "$PUBKEY" -signature SHA256SUMS.sig SHA256SUMS >/dev/null ||
  reject "signature does not verify with $PUBKEY"

echo "Checking listed paths ..."
line_re='^[0-9a-f]{64}  [A-Za-z0-9._+@:=][A-Za-z0-9._+@:=/-]*$'
while IFS= read -r line; do
  [[ "$line" =~ $line_re ]] || reject "malformed SHA256SUMS line: $line"
  path=${line:66}
  case "/$path/" in
    */../* | */./* | *//*) reject "unsafe path in SHA256SUMS: $path" ;;
  esac
done <SHA256SUMS
dups=$(cut -c67- SHA256SUMS | sort | uniq -d)
[[ -z "$dups" ]] || reject "duplicate paths in SHA256SUMS: $dups"

echo "Checking the bundle holds exactly the listed files ..."
special=$(find . ! -type f ! -type d -print | head -5)
[[ -z "$special" ]] || reject "symlink or special file in bundle: $special"
listed=$(cut -c67- SHA256SUMS | LC_ALL=C sort)
present=$(find . -type f ! -path ./SHA256SUMS ! -path ./SHA256SUMS.sig -print | sed 's|^\./||' | LC_ALL=C sort)
if [[ "$listed" != "$present" ]]; then
  diff <(printf '%s\n' "$listed") <(printf '%s\n' "$present") | grep '^[<>]' | head -10 >&2 || true
  reject "bundle contents differ from SHA256SUMS (< listed only, > present only)"
fi

echo "Verifying $(wc -l <SHA256SUMS | tr -d ' ') checksums ..."
sumcheck || reject "checksum mismatch"

# bundle.json is covered by the signature now, so reading it is safe.
[[ -f bundle.json ]] || reject "bundle.json missing"
key_id=$(openssl pkey -pubin -in "$PUBKEY" -outform DER | shasum256)
claimed=$(sed -n 's/.*"key_id":"\([0-9a-f]*\)".*/\1/p' bundle.json)
[[ "$claimed" == "$key_id" ]] || reject "bundle.json key_id ${claimed:-<none>} is not the trusted key $key_id"

echo "Bundle verified."
