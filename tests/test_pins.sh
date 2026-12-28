#!/usr/bin/env bash
# Every place that names a base image agrees with the Containerfile:
#   - shipwright/build.yaml approves exactly the Containerfile's FROM images
#   - docs/SURVEY.md records each digest
#   - clavis-gitops (when $CLAVIS_GITOPS points at a checkout) has a
#     digest-only mirror entry for each image in buildah-airgap.yaml, at the
#     repository name transfer/publish.sh pushes to, and its SURVEY records
#     each digest
# A base bump that misses one of them otherwise fails only at build time, as
# a pull error in the deny-egress namespace.
# Usage: tests/test_pins.sh   (needs yq; CLAVIS_GITOPS defaults to ../clavis-gitops)
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=transfer/lib.sh
. "$here/transfer/lib.sh"
gitops=${CLAVIS_GITOPS:-$here/../clavis-gitops}
fails=0
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }
pass() { echo "PASS  $*"; }

froms=$(awk 'toupper($1) == "FROM" { print $2 }' "$here/Containerfile" | sort -u)
[[ -n "$froms" ]] || { echo "no FROM lines in Containerfile" >&2; exit 1; }
approved=$(yq '.spec.paramValues[] | select(.name == "approved-base-images") | .value' "$here/shipwright/build.yaml" |
  tr ' ' '\n' | sed '/^$/d' | sort -u)
if [[ "$froms" == "$approved" ]]; then pass "build.yaml approves exactly the Containerfile's FROM images"
else fail "build.yaml approved list differs from the Containerfile"; diff <(echo "$froms") <(echo "$approved") | sed 's/^/      /' || true; fi

check_survey() { # <survey file> <label>
  local ref missing=0
  for ref in $froms; do
    grep -qF "${ref##*@}" "$1" || { fail "$2 does not record ${ref##*@} ($ref)"; missing=1; }
  done
  [[ $missing -eq 1 ]] || pass "$2 records every base digest"
}
check_survey "$here/docs/SURVEY.md" "docs/SURVEY.md"

if [[ -d "$gitops/infrastructure" ]]; then
  conf=$(yq 'select(.metadata.name == "buildah-airgap-registries") | .data["registries.conf"]' "$gitops/infrastructure/buildah-airgap.yaml")
  for ref in $froms; do
    repo=${ref%@*}; repo=${repo%%:*}
    want="image-registry.openshift-image-registry.svc:5000/clavis-transfer/$(mirror_name "$ref")"
    block=$(awk -v p="prefix = \"$repo\"" '$0 == p {f=1; next} /^\[\[registry\]\]/ {f=0} f' <<<"$conf")
    if grep -qF "location = \"$want\"" <<<"$block" && grep -qF 'pull-from-mirror = "digest-only"' <<<"$block"; then
      pass "clavis-gitops mirrors $repo at $want, digest-only"
    else
      fail "clavis-gitops buildah-airgap.yaml has no digest-only mirror for $repo at $want"
    fi
  done
  check_survey "$gitops/docs/SURVEY.md" "clavis-gitops docs/SURVEY.md"
else
  echo "SKIP  clavis-gitops checks (no checkout at $gitops; set CLAVIS_GITOPS)"
fi

exit "$fails"
