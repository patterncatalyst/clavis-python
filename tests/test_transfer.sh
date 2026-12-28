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
export CLAVIS_TRANSFER_STATE=$work/state
# shellcheck source=transfer/lib.sh
. "$here/transfer/lib.sh"

"$here/transfer/transfer-key.sh" "$work/key" >/dev/null
"$here/transfer/transfer-key.sh" "$work/other" >/dev/null

sign() { # <bundle>: rewrite SHA256SUMS over every file and sign it
  (cd "$1" && find . -type f ! -name 'SHA256SUMS*' -print | sed 's|^\./||' | LC_ALL=C sort |
    while IFS= read -r f; do sha "$f"; done >SHA256SUMS)
  openssl dgst -sha256 -sign "$work/key/transfer-key.pem" -out "$1/SHA256SUMS.sig" "$1/SHA256SUMS"
}

key_id=$(openssl pkey -pubin -in "$work/key/transfer-key.pub.pem" -outform DER | sha | cut -c1-64)

fresh() { # <name> [created]: a minimal valid bundle
  local b=$work/$1 src=$work/src-$1 created=${2:-2026-12-28T12:00:00Z}
  mkdir -p "$b/rpms" "$b/wheels" "$src/airgap" "$src/vendor/demo-0.1.0"
  echo "# airgap" >"$src/airgap/README.md"
  echo "FROM scratch" >"$src/Containerfile"
  tar -cf "$b/source.tar" -C "$src" airgap Containerfile
  echo '{}' >"$src/vendor/demo-0.1.0/.cargo-checksum.json"
  tar -cf "$b/crates.tar" -C "$src" vendor
  echo rpm >"$b/rpms/demo-1.0-1.el10.x86_64.rpm"
  echo whl >"$b/wheels/demo-1.0-py3-none-any.whl"
  printf '{"commit":"0123abcd","created":"%s","key_id":"%s"}\n' "$created" "$key_id" >"$b/bundle.json"
  sign "$b"
  echo "$b"
}

expect() { # <accept|reject:reason> <label> <command...>
  local want=$1 label=$2 reason=; shift 2
  # A rejection counts only when the script says why, and the reason must be
  # the check under test: an earlier, unrelated check cannot pass for it, and
  # a crash or a missing execute bit cannot pass as a rejection.
  if [[ $want == reject:* ]]; then reason=${want#reject:}; want=reject; fi
  if "$@" >"$work/out" 2>&1; then got=accept
  elif grep -E '^(REJECTED|ERROR): ' "$work/out" | grep -qF -- "$reason"; then got=reject
  elif grep -qE '^(REJECTED|ERROR): ' "$work/out"; then got="reject for another reason"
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

# craft <tar> <spec...>: write a tar whose members the tar CLI would refuse to
# create. Each spec is name:type[:target|mode], type f (file), l (symlink).
craft() {
  python3 -I - "$@" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w") as t:
    for spec in sys.argv[2:]:
        name, kind, *rest = spec.split(":")
        info = tarfile.TarInfo(name)
        if kind == "l":
            info.type, info.linkname = tarfile.SYMTYPE, rest[0]
            t.addfile(info)
        else:
            data = b"x\n"
            info.size, info.mode = len(data), int(rest[0], 8) if rest else 0o644
            t.addfile(info, io.BytesIO(data))
PY
}

b=$(fresh ok)
expect accept "untouched bundle" "$verify" "$b" "$pub"
expect reject:"signature does not verify" "untouched bundle, wrong public key" "$verify" "$b" "$work/other/transfer-key.pub.pem"
expect accept "ingest unpacks a verified bundle" "$ingest" "$b" "$pub" "$work/ingest-ok"
[[ -f "$work/ingest-ok/context/airgap/vendor/demo-0.1.0/.cargo-checksum.json" &&
   -f "$work/ingest-ok/context/airgap/rpms/demo-1.0-1.el10.x86_64.rpm" &&
   -f "$work/ingest-ok/.verified" ]] ||
  { echo "FAIL  ingest did not lay out airgap/ and .verified"; fails=$((fails + 1)); }
read -r _ ctx_sum <"$work/ingest-ok/.verified"
[[ "$ctx_sum" == "$(context_sum "$work/ingest-ok/context")" ]] ||
  { echo "FAIL  .verified does not match the context"; fails=$((fails + 1)); }
expect accept "the same bundle ingested again" "$ingest" "$b" "$pub" "$work/ingest-again"

b=$(fresh older 2026-12-27T12:00:00Z)
expect accept "an older bundle still verifies" "$verify" "$b" "$pub"
expect reject:"is not newer than the last accepted" "ingest refuses an older bundle (replay)" "$ingest" "$b" "$pub" "$work/ingest-older"

b=$(fresh newer 2026-12-29T12:00:00Z)
expect accept "ingest accepts a newer bundle" "$ingest" "$b" "$pub" "$work/ingest-newer"
rm -rf "$CLAVIS_TRANSFER_STATE"  # the cases below test other checks

b=$(fresh modified); echo tampered >>"$b/wheels/demo-1.0-py3-none-any.whl"
expect reject:"checksum mismatch" "a file changed after signing" "$verify" "$b" "$pub"
expect reject:"checksum mismatch" "ingest refuses that bundle" "$ingest" "$b" "$pub" "$work/ingest-bad"
[[ ! -e "$work/ingest-bad/context" ]] || { echo "FAIL  ingest unpacked a rejected bundle"; fails=$((fails + 1)); }

b=$(fresh extra); echo evil >"$b/wheels/evil-1.0-py3-none-any.whl"
expect reject:"contents differ" "an extra file not in SHA256SUMS" "$verify" "$b" "$pub"

b=$(fresh missing); rm "$b/rpms/demo-1.0-1.el10.x86_64.rpm"
expect reject:"contents differ" "a listed file removed" "$verify" "$b" "$pub"

b=$(fresh symlink); ln -s /etc/passwd "$b/wheels/link.whl"
expect reject:"symlink or special file" "a symlink in the bundle" "$verify" "$b" "$pub"
expect reject:"symlink or special file" "ingest keeps the symlink and refuses it" "$ingest" "$b" "$pub" "$work/ingest-link"

b=$(fresh resigned); echo evil >"$b/wheels/evil-1.0-py3-none-any.whl"; sign "$b"
openssl dgst -sha256 -sign "$work/other/transfer-key.pem" -out "$b/SHA256SUMS.sig" "$b/SHA256SUMS"
expect reject:"signature does not verify" "re-signed with an untrusted key" "$verify" "$b" "$pub"

b=$(fresh traversal)
printf '%s  wheels/../bundle.json\n' "$(sha "$b/bundle.json" | cut -c1-64)" >>"$b/SHA256SUMS"
openssl dgst -sha256 -sign "$work/key/transfer-key.pem" -out "$b/SHA256SUMS.sig" "$b/SHA256SUMS"
expect reject:"unsafe path" "a '..' path in signed SHA256SUMS" "$verify" "$b" "$pub"

b=$(fresh dup); sed -n 1p "$b/SHA256SUMS" >>"$b/SHA256SUMS"
openssl dgst -sha256 -sign "$work/key/transfer-key.pem" -out "$b/SHA256SUMS.sig" "$b/SHA256SUMS"
expect reject:"duplicate paths" "a duplicate line in signed SHA256SUMS" "$verify" "$b" "$pub"

b=$(fresh nokeyid); printf '{"commit":"0123abcd","created":"2026-12-28T12:00:00Z"}\n' >"$b/bundle.json"; sign "$b"
expect reject:"key_id" "bundle.json without the signing key id" "$verify" "$b" "$pub"

b=$(fresh linkintar)
craft "$b/source.tar" airgap/README.md:f "airgap/rpms:l:$work/outside-dir"; sign "$b"
expect reject:"link, special file or setuid" "ingest: a symlink beside airgap/README.md" "$ingest" "$b" "$pub" "$work/ingest-tar"

b=$(fresh dotdot)
craft "$b/source.tar" airgap/README.md:f ../escaped:f; sign "$b"
expect reject:"unsafe path" "ingest: a '..' member in source.tar" "$ingest" "$b" "$pub" "$work/ingest-dotdot"

b=$(fresh setuid)
craft "$b/source.tar" airgap/README.md:f bin/tool:f:4755; sign "$b"
expect reject:"link, special file or setuid" "ingest: a setuid member in source.tar" "$ingest" "$b" "$pub" "$work/ingest-suid"

b=$(fresh badcrates); mkdir -p "$work/evil2/other"; echo x >"$work/evil2/other/f"
tar -cf "$b/crates.tar" -C "$work/evil2" other; sign "$b"
expect reject:"outside vendor/" "ingest: crates.tar outside vendor/" "$ingest" "$b" "$pub" "$work/ingest-crates"

if [[ $fails -gt 0 ]]; then
  echo "$fails failure(s)"
  exit 1
fi
echo "all transfer tests passed"
