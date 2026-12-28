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
#   <out>/.verified         SHA-256 of SHA256SUMS and of the unpacked context;
#                           transfer/publish.sh refuses to run without a match
#
# Replay guard: the high side records the last accepted bundle in
# $CLAVIS_TRANSFER_STATE (default ~/.local/state/clavis-transfer). A bundle
# created before it is refused; the same bundle may be ingested again.
#
# Usage: transfer/ingest-bundle.sh <bundle-dir> <trusted-public-key.pem> <out-dir>
set -euo pipefail

[[ $# -eq 3 ]] || { echo "usage: $0 <bundle-dir> <trusted-public-key.pem> <out-dir>" >&2; exit 2; }
SRC=$1
PUBKEY=$2
OUT=$3
here=$(cd "$(dirname "$0")" && pwd)
STATE=${CLAVIS_TRANSFER_STATE:-$HOME/.local/state/clavis-transfer}

die() { echo "ERROR: $*" >&2; exit 1; }
reject() { echo "REJECTED: $*" >&2; exit 1; }
# shellcheck source=transfer/lib.sh
. "$here/lib.sh"
[[ -d "$SRC" ]] || die "no such bundle dir: $SRC"
[[ ! -e "$OUT" ]] || die "$OUT exists; choose a new directory"

# Only the top directory is private: the files inside keep ordinary modes,
# because the build reads the context as a user ID other than the one that
# unpacked it.
mkdir -p "$(dirname "$OUT")"
mkdir -m 0700 "$OUT"
umask 022
complete=false
# A rejected or half-unpacked bundle leaves nothing behind.
trap '[[ $complete == true ]] || rm -rf "$OUT"' EXIT
BUNDLE=$OUT/bundle
# -P copies symlinks as symlinks, so verify-bundle.sh sees and rejects them.
cp -RP "$SRC" "$BUNDLE"
"$here/verify-bundle.sh" "$BUNDLE" "$PUBKEY"

json() { sed -n "s/.*\"$1\":\"\\([^\"]*\\)\".*/\\1/p" "$BUNDLE/bundle.json"; }
created=$(json created)
commit=$(json commit)
sums=$(sha "$BUNDLE/SHA256SUMS" | cut -c1-64)
[[ "$created" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] ||
  reject "bundle.json has no creation time"
if [[ -f "$STATE/last-accepted" ]]; then
  read -r last_created last_commit last_sums <"$STATE/last-accepted"
  if [[ "$sums" != "$last_sums" && ! "$created" > "$last_created" ]]; then
    reject "bundle created $created is not newer than the last accepted bundle ($last_created, commit $last_commit)"
  fi
fi

# Archive members must stay inside the target directory: no absolute paths, no
# "..", nothing but regular files and directories, and no setuid, setgid or
# sticky bits.
check_tar() { # <archive> <required-prefix or "">
  local bad
  bad=$(tar -tvf "$1" | awk '$1 !~ /^[-d]/ || $1 ~ /[sStT]/' | head -3 || true)
  [[ -z "$bad" ]] || reject "$1 holds a link, special file or setuid bit: $bad"
  bad=$(tar -tf "$1" | grep -E '^/|(^|/)\.\.(/|$)' | head -3 || true)
  [[ -z "$bad" ]] || reject "$1 holds an unsafe path: $bad"
  if [[ -n "$2" ]]; then
    bad=$(tar -tf "$1" | grep -v "^$2" | head -3 || true)
    [[ -z "$bad" ]] || reject "$1 holds a path outside $2: $bad"
  fi
}
check_tar "$BUNDLE/source.tar" ""
check_tar "$BUNDLE/crates.tar" "vendor/"

ctx=$OUT/context
mkdir -p "$ctx"
# -o: files belong to the user running ingest, not the owner in the archive.
tar -xof "$BUNDLE/source.tar" -C "$ctx"
[[ -f "$ctx/airgap/README.md" ]] || reject "source tree has no airgap/ directory"
mkdir -p "$ctx/airgap/rpms" "$ctx/airgap/wheels"
cp "$BUNDLE"/rpms/*.rpm "$ctx/airgap/rpms/"
cp "$BUNDLE"/wheels/* "$ctx/airgap/wheels/"
tar -xof "$BUNDLE/crates.tar" -C "$ctx/airgap"

printf '%s %s\n' "$sums" "$(context_sum "$ctx")" >"$OUT/.verified"

mkdir -p "$STATE"
printf '%s %s %s\n' "$created" "$commit" "$sums" >"$STATE/last-accepted"
complete=true

echo "context: $ctx"
echo "  commit $commit, created $created"
echo "  $(find "$ctx/airgap/rpms" -type f | wc -l | tr -d ' ') rpms, $(find "$ctx/airgap/wheels" -type f | wc -l | tr -d ' ') wheels and sdists, $(find "$ctx/airgap/vendor" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ') crates"
