#!/usr/bin/env bash
# High side: copy a transfer bundle into a private directory, verify the copy,
# then unpack it into a build context. Nothing is unpacked unless
# verify-bundle.sh accepts the whole bundle, and every later step reads the
# verified copy, never the transfer media.
#
#   <out>/                  mode 0700, so only the ingesting user can change it
#   <out>/bundle/           the verified copy of the bundle
#   <out>/context/          the source tree at the bundle's commit
#   <out>/context/airgap/   rpms/, wheels/ and vendor/ for the hermetic build
#   <out>/.verified         SHA-256 of the accepted SHA256SUMS; publish.sh
#                           publishes only that bundle, unpacked again
#
# Replay guard: the high side records the last accepted bundle in
# $CLAVIS_TRANSFER_STATE (default ~/.local/state/clavis-transfer). A bundle
# created before it is refused; the same bundle may be ingested again.
#
# Usage: transfer/ingest-bundle.sh <bundle-dir> <trusted-public-key.pem> <out-dir>
set -euo pipefail

[[ $# -eq 3 ]] || { echo "usage: $0 <bundle-dir> <trusted-public-key.pem> <out-dir>" >&2; exit 2; }
SRC=$1
OUT=$3
here=$(cd "$(dirname "$0")" && pwd)

die() { echo "ERROR: $*" >&2; exit 1; }
reject() { echo "REJECTED: $*" >&2; exit 1; }
# shellcheck source=transfer/lib.sh
. "$here/lib.sh"
PUBKEY=$(abspath "$2") || die "cannot read public key: $2"
[[ -d "$SRC" ]] || die "no such bundle dir: $SRC"
# Copy the directory the path resolves to, never a symlink to it.
SRC=$(cd "$SRC" && pwd -P)
[[ ! -e "$OUT" ]] || die "$OUT exists; choose a new directory"

# Only the top directory is private: the files inside keep ordinary modes,
# because the build reads the context as a user ID other than the one that
# unpacked it.
mkdir -p "$(dirname "$OUT")"
mkdir -m 0700 "$OUT"
umask 022
complete=false
# A rejected or half-unpacked bundle leaves nothing behind.
trap '[[ $complete == true ]] || { chmod -R u+rwX "$OUT" 2>/dev/null; rm -rf "$OUT"; }' EXIT
BUNDLE=$OUT/bundle
mkdir "$BUNDLE"
# -P copies symlinks inside the bundle as symlinks, so verify-bundle.sh sees
# and rejects them.
cp -RP "$SRC/." "$BUNDLE/"
"$here/verify-bundle.sh" "$BUNDLE" "$PUBKEY"

created=$(bundle_field "$BUNDLE" created)
commit=$(bundle_field "$BUNDLE" commit)
sums=$(sha "$BUNDLE/SHA256SUMS" | cut -c1-64)
[[ "$created" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
  reject "bundle.json has no creation time"
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || reject "bundle.json has no 40-hex commit"
if read_state && [[ "$sums" != "$last_sums" && ! "$created" > "$last_created" ]]; then
  reject "bundle created $created is not newer than the last accepted bundle ($last_created, commit $last_commit)"
fi

ctx=$OUT/context
unpack_context "$BUNDLE" "$ctx"
printf '%s\n' "$sums" >"$OUT/.verified"
write_state "$created" "$commit" "$sums"
complete=true

echo "context: $ctx"
echo "  commit $commit, created $created"
echo "  $(find "$ctx/airgap/rpms" -type f | wc -l | tr -d ' ') rpms, $(find "$ctx/airgap/wheels" -type f | wc -l | tr -d ' ') wheels and sdists, $(find "$ctx/airgap/vendor" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ') crates"
