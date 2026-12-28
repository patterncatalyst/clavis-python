#!/usr/bin/env bash
# High side: verify a transfer bundle, then unpack it into a build context.
# Nothing is unpacked unless verify-bundle.sh accepts the whole bundle.
#
#   <out>/context/          the source tree at the bundle's commit
#   <out>/context/airgap/   rpms/, wheels/ and vendor/ for the hermetic build
#
# The base images stay in the bundle; transfer/publish.sh pushes them and the
# context to the internal registry. scripts/build-airgap.sh builds the context
# locally.
#
# Usage: transfer/ingest-bundle.sh <bundle-dir> <trusted-public-key.pem> <out-dir>
set -euo pipefail

[[ $# -eq 3 ]] || { echo "usage: $0 <bundle-dir> <trusted-public-key.pem> <out-dir>" >&2; exit 2; }
BUNDLE=$1
PUBKEY=$2
OUT=$3
here=$(cd "$(dirname "$0")" && pwd)

die() { echo "ERROR: $*" >&2; exit 1; }
[[ ! -e "$OUT" ]] || die "$OUT exists; choose a new directory"

"$here/verify-bundle.sh" "$BUNDLE" "$PUBKEY"

# Archive members must stay inside the target directory: no absolute paths, no
# "..", and nothing but regular files and directories.
check_tar() { # <archive> <required-prefix or "">
  local bad
  bad=$(tar -tvf "$1" | awk '$1 !~ /^[-d]/' | head -3)
  [[ -z "$bad" ]] || die "$1 holds a link or special file: $bad"
  bad=$(tar -tf "$1" | grep -E '^/|(^|/)\.\.(/|$)' | head -3 || true)
  [[ -z "$bad" ]] || die "$1 holds an unsafe path: $bad"
  if [[ -n "$2" ]]; then
    bad=$(tar -tf "$1" | grep -v "^$2" | head -3 || true)
    [[ -z "$bad" ]] || die "$1 holds a path outside $2: $bad"
  fi
}
check_tar "$BUNDLE/source.tar" ""
check_tar "$BUNDLE/crates.tar" "vendor/"

ctx=$OUT/context
mkdir -p "$ctx"
tar -xf "$BUNDLE/source.tar" -C "$ctx"
[[ -f "$ctx/airgap/README.md" ]] || die "source tree has no airgap/ directory"
mkdir -p "$ctx/airgap/rpms" "$ctx/airgap/wheels"
cp "$BUNDLE"/rpms/*.rpm "$ctx/airgap/rpms/"
cp "$BUNDLE"/wheels/* "$ctx/airgap/wheels/"
tar -xf "$BUNDLE/crates.tar" -C "$ctx/airgap"

echo "context: $ctx"
echo "  commit $(sed -n 's/.*"commit":"\([0-9a-f]*\)".*/\1/p' "$BUNDLE/bundle.json")"
echo "  $(find "$ctx/airgap/rpms" -type f | wc -l | tr -d ' ') rpms, $(find "$ctx/airgap/wheels" -type f | wc -l | tr -d ' ') wheels and sdists, $(find "$ctx/airgap/vendor" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ') crates"
