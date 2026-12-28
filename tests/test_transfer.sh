#!/usr/bin/env bash
# Offline tests for transfer/verify-bundle.sh and transfer/ingest-bundle.sh.
# Builds a small signed bundle with a throwaway key, checks it is accepted,
# then checks that each tampering is rejected. No network, no cluster.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
verify=$here/transfer/verify-bundle.sh
ingest=$here/transfer/ingest-bundle.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

if command -v sha256sum >/dev/null; then sha() { sha256sum "$@"; }
else sha() { shasum -a 256 "$@"; }; fi

"$here/transfer/transfer-key.sh" "$work/key" >/dev/null
"$here/transfer/transfer-key.sh" "$work/other" >/dev/null

sign() { # <bundle>: rewrite SHA256SUMS over every file and sign it
  (cd "$1" && find . -type f ! -name 'SHA256SUMS*' -print | sed 's|^\./||' | LC_ALL=C sort |
    while IFS= read -r f; do sha "$f"; done >SHA256SUMS)
  openssl dgst -sha256 -sign "$work/key/transfer-key.pem" -out "$1/SHA256SUMS.sig" "$1/SHA256SUMS"
}

fresh() { # <name>: a minimal valid bundle
  local b=$work/$1 src=$work/src-$1
  mkdir -p "$b/rpms" "$b/wheels" "$src/airgap" "$src/vendor/demo-0.1.0"
  echo "# airgap" >"$src/airgap/README.md"
  echo "FROM scratch" >"$src/Containerfile"
  tar -cf "$b/source.tar" -C "$src" airgap Containerfile
  echo '{}' >"$src/vendor/demo-0.1.0/.cargo-checksum.json"
  tar -cf "$b/crates.tar" -C "$src" vendor
  echo rpm >"$b/rpms/demo-1.0-1.el10.x86_64.rpm"
  echo whl >"$b/wheels/demo-1.0-py3-none-any.whl"
  echo '{"commit":"0123abcd"}' >"$b/bundle.json"
  sign "$b"
  echo "$b"
}

expect() { # <accept|reject> <label> <command...>
  local want=$1 label=$2; shift 2
  # A rejection counts only when the script itself says why, so a crash or a
  # missing execute bit cannot pass as a rejection.
  if "$@" >"$work/out" 2>&1; then got=accept
  elif grep -qE '^(REJECTED|ERROR): ' "$work/out"; then got=reject
  else got=crash; fi
  if [[ $got == "$want" ]]; then
    printf 'PASS  %-55s (%s)\n' "$label" "$got"
  else
    printf 'FAIL  %-55s (wanted %s, got %s)\n' "$label" "$want" "$got"
    sed 's/^/      /' "$work/out"
    fails=$((fails + 1))
  fi
}

pub=$work/key/transfer-key.pub.pem

b=$(fresh ok)
expect accept "untouched bundle" "$verify" "$b" "$pub"
expect reject "untouched bundle, wrong public key" "$verify" "$b" "$work/other/transfer-key.pub.pem"
expect accept "ingest unpacks a verified bundle" "$ingest" "$b" "$pub" "$work/ingest-ok"
[[ -f "$work/ingest-ok/context/airgap/vendor/demo-0.1.0/.cargo-checksum.json" &&
   -f "$work/ingest-ok/context/airgap/rpms/demo-1.0-1.el10.x86_64.rpm" ]] ||
  { echo "FAIL  ingest did not lay out airgap/"; fails=$((fails + 1)); }

b=$(fresh modified); echo tampered >>"$b/wheels/demo-1.0-py3-none-any.whl"
expect reject "a file changed after signing" "$verify" "$b" "$pub"
expect reject "ingest refuses that bundle" "$ingest" "$b" "$pub" "$work/ingest-bad"
[[ ! -e "$work/ingest-bad/context" ]] || { echo "FAIL  ingest unpacked a rejected bundle"; fails=$((fails + 1)); }

b=$(fresh extra); echo evil >"$b/wheels/evil-1.0-py3-none-any.whl"
expect reject "an extra file not in SHA256SUMS" "$verify" "$b" "$pub"

b=$(fresh missing); rm "$b/rpms/demo-1.0-1.el10.x86_64.rpm"
expect reject "a listed file removed" "$verify" "$b" "$pub"

b=$(fresh symlink); ln -s /etc/passwd "$b/wheels/link.whl"
expect reject "a symlink in the bundle" "$verify" "$b" "$pub"

b=$(fresh resigned); echo evil >"$b/wheels/evil-1.0-py3-none-any.whl"; sign "$b"
openssl dgst -sha256 -sign "$work/other/transfer-key.pem" -out "$b/SHA256SUMS.sig" "$b/SHA256SUMS"
expect reject "re-signed with an untrusted key" "$verify" "$b" "$pub"

b=$(fresh traversal); printf x >"$work/outside"  # exists, so only the path checks can catch it
printf '%s  ../outside\n' "$(printf x | sha | cut -c1-64)" >>"$b/SHA256SUMS"
openssl dgst -sha256 -sign "$work/key/transfer-key.pem" -out "$b/SHA256SUMS.sig" "$b/SHA256SUMS"
expect reject "a '..' path in signed SHA256SUMS" "$verify" "$b" "$pub"

b=$(fresh badtar); mkdir -p "$work/evil"; ln -s /etc "$work/evil/airgap"
tar -cf "$b/source.tar" -C "$work/evil" airgap; sign "$b"
expect reject "ingest: a symlink inside source.tar" "$ingest" "$b" "$pub" "$work/ingest-tar"

b=$(fresh badcrates); mkdir -p "$work/evil2/other"; echo x >"$work/evil2/other/f"
tar -cf "$b/crates.tar" -C "$work/evil2" other; sign "$b"
expect reject "ingest: crates.tar outside vendor/" "$ingest" "$b" "$pub" "$work/ingest-crates"

if [[ $fails -gt 0 ]]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all transfer tests passed"
