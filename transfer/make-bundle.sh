#!/usr/bin/env bash
# Low side (connected): build a signed transfer bundle holding every input the
# hermetic high-side build needs, and nothing else.
#
#   source.tar      git archive of HEAD (the tree must be clean)
#   wheels/         exactly the hashed files uv.lock and build-inputs/*.txt name
#                   (transfer/fetch-inputs.py): sdists for cffi and cryptography,
#                   CPython 3.14 x86_64 wheels for the rest
#   rpms/           the closure of build-inputs/build-rpms.txt, resolved and
#                   downloaded inside the pinned build base image
#   crates.tar      `cargo vendor --locked` of the cryptography sdist's Cargo.lock
#   images/<name>/  each FROM image, copied by digest (all architectures, so the
#                   index digest the Containerfile pins is preserved)
#   bundle.json     commit, creation time, signing key id and image references
#   SHA256SUMS      checksum of every file above
#   SHA256SUMS.sig  ECDSA P-256 signature over SHA256SUMS (transfer-key.sh)
#
# Usage: transfer/make-bundle.sh [--dry-run] <out-dir> <transfer-key.pem>
# Needs: git, uv, python3, podman, skopeo, openssl, sha256sum (or shasum).
set -euo pipefail

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
  shift
fi
[[ $# -eq 2 ]] || { echo "usage: $0 [--dry-run] <out-dir> <transfer-key.pem>" >&2; exit 2; }
OUT=$1
KEY=$2
SDISTS=(cffi cryptography)

die() { echo "ERROR: $*" >&2; exit 1; }
for tool in git uv python3 podman skopeo openssl; do
  command -v "$tool" >/dev/null || die "$tool not found"
done
# shellcheck source=transfer/lib.sh
. "$(dirname "$0")/lib.sh"

[[ -r "$KEY" ]] || die "cannot read signing key: $KEY"
case "$(ls -l "$KEY" | cut -c5-10)" in
  ------) ;;
  *) echo "WARNING: $KEY is readable by group or others; chmod 600 it" >&2 ;;
esac
[[ ! -e "$OUT" ]] || die "$OUT exists; choose a new directory"
mkdir -p "$(dirname "$OUT")"
OUT="$(cd "$(dirname "$OUT")" && pwd)/$(basename "$OUT")"
KEY="$(cd "$(dirname "$KEY")" && pwd)/$(basename "$KEY")"
cd "$(dirname "$0")/.."
[[ -z "$(git status --porcelain --untracked-files=no)" ]] || die "working tree has uncommitted changes"
commit=$(git rev-parse HEAD)

# Base images: every FROM in the Containerfile, which must be pinned by digest.
images=()
while IFS= read -r ref; do images+=("$ref"); done < <(awk 'toupper($1) == "FROM" { print $2 }' Containerfile)
build_base=${images[0]}
for ref in "${images[@]}"; do
  [[ "$ref" =~ ^[a-z0-9.-]+(:[0-9]+)?/[a-z0-9._/-]+@sha256:[0-9a-f]{64}$ ]] ||
    die "FROM $ref is not a registry reference pinned by digest"
done
rpms=()
while IFS= read -r r; do rpms+=("$r"); done < <(grep -v '^#' build-inputs/build-rpms.txt | grep .)

if [[ "$DRY_RUN" == true ]]; then
  echo "[dry-run] commit $commit"
  echo "[dry-run] wheels: uv.lock (no dev) + build-inputs/build-requirements.txt + build-inputs/uv-bootstrap.txt; sdists for ${SDISTS[*]}"
  echo "[dry-run] rpms: closure of ${rpms[*]} inside $build_base"
  echo "[dry-run] images: ${images[*]}"
  exit 0
fi

work=$(mktemp -d)
complete=false
# A half-written bundle is unsigned and useless; remove it on failure.
trap 'rm -rf "$work"; [[ $complete == true ]] || rm -rf "$OUT"' EXIT
umask 022
mkdir -p "$OUT/wheels" "$OUT/rpms" "$OUT/images"

echo "== source ($commit)"
git archive --format=tar -o "$OUT/source.tar" "$commit"

echo "== wheels and sdists"
uv export --frozen --no-dev --no-emit-project --format requirements-txt -o "$work/requirements.txt" >/dev/null
sdist_args=()
for s in "${SDISTS[@]}"; do sdist_args+=(--sdist "$s"); done
python3 -I transfer/fetch-inputs.py --dest "$OUT/wheels" "${sdist_args[@]}" \
  "$work/requirements.txt" build-inputs/build-requirements.txt build-inputs/uv-bootstrap.txt >/dev/null
echo "$(find "$OUT/wheels" -type f | wc -l | tr -d ' ') files"

echo "== rpms and crates (inside $build_base)"
cp "$OUT"/wheels/cryptography-*.tar.gz "$work/"
# One container: resolve the RPM closure against the pinned base, install it
# from those files, then vendor cryptography's crates with the same cargo the
# high-side build will use. GNU tar writes a reproducible crates.tar.
podman run --rm --quiet --pull=missing \
  -v "$OUT:/out:Z" -v "$work:/work:Z" \
  "$build_base" bash -euo pipefail -c '
    # The later install empties dnf'"'"'s download directory, so download to a
    # scratch directory and copy the closure into the bundle first.
    dnf install -y -q --downloadonly --downloaddir=/tmp/rpms --setopt=install_weak_deps=False "$@" >/dev/null
    cp /tmp/rpms/*.rpm /out/rpms/
    dnf install -y -q --disablerepo="*" --setopt=install_weak_deps=False /tmp/rpms/*.rpm >/dev/null
    mkdir /tmp/sdist && tar -xzf /work/cryptography-*.tar.gz -C /tmp/sdist --strip-components=1
    cargo vendor --quiet --locked --versioned-dirs --manifest-path /tmp/sdist/Cargo.toml /tmp/vendor >/dev/null
    tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C /tmp -cf /out/crates.tar vendor
  ' rpms "${rpms[@]}"
echo "$(find "$OUT/rpms" -type f | wc -l | tr -d ' ') rpms"

echo "== base images"
image_json=()
for ref in "${images[@]}"; do
  name=$(mirror_name "$ref")
  skopeo copy --quiet --all --preserve-digests "docker://$ref" "dir:$OUT/images/$name"
  image_json+=("{\"ref\":\"$ref\",\"dir\":\"images/$name\"}")
  echo "$name"
done

key_id=$(openssl pkey -in "$KEY" -pubout -outform DER | sha | cut -c1-64)
printf '{"commit":"%s","created":"%s","key_id":"%s","rpms_resolved_in":"%s","images":[%s]}\n' \
  "$commit" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$key_id" "$build_base" "$(IFS=,; echo "${image_json[*]}")" \
  >"$OUT/bundle.json"

echo "== SHA256SUMS and signature"
(cd "$OUT" && find . -type f -print | sed 's|^\./||' | LC_ALL=C sort | while IFS= read -r f; do sha "$f"; done >"$work/SHA256SUMS")
mv "$work/SHA256SUMS" "$OUT/SHA256SUMS"
openssl dgst -sha256 -sign "$KEY" -out "$OUT/SHA256SUMS.sig" "$OUT/SHA256SUMS"
complete=true
echo "bundle $OUT: $(wc -l <"$OUT/SHA256SUMS" | tr -d ' ') files, $(du -sh "$OUT" | cut -f1)"
