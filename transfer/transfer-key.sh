#!/usr/bin/env bash
# Create the low-side transfer signing key: ECDSA P-256, signatures over
# SHA-256 (both FIPS 140-3 approved). The private key signs bundles on the low
# side and never crosses the gap; the public key is installed on the high-side
# ingest host ahead of time, through a channel other than the bundle itself.
#
# Usage: transfer/transfer-key.sh <key-dir>
# Writes <key-dir>/transfer-key.pem (0600) and <key-dir>/transfer-key.pub.pem.
# A production low side keeps the private key in an HSM or KMS instead.
set -euo pipefail

[[ $# -eq 1 ]] || { echo "usage: $0 <key-dir>" >&2; exit 2; }
dir=$1
command -v openssl >/dev/null || { echo "ERROR: openssl not found" >&2; exit 1; }
[[ ! -e "$dir/transfer-key.pem" ]] || { echo "ERROR: $dir/transfer-key.pem exists; refusing to overwrite" >&2; exit 1; }

umask 077
mkdir -p "$dir"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$dir/transfer-key.pem"
openssl pkey -in "$dir/transfer-key.pem" -pubout -out "$dir/transfer-key.pub.pem"
chmod 0644 "$dir/transfer-key.pub.pem"
echo "private: $dir/transfer-key.pem (keep on the low side)"
echo "public:  $dir/transfer-key.pub.pem (install on the ingest host)"
