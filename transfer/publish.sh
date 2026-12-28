#!/usr/bin/env bash
# High side: publish an ingested bundle to the cluster. Run only after
# ingest-bundle.sh has accepted the bundle and unpacked the context.
#
#   1. base images -> clavis-transfer/<name>, copied by digest from the bundle
#   2. the context (source + airgap/) -> clavis-transfer/clavis-python-source,
#      an OCI image the Shipwright Build uses as its source, tagged with the
#      bundle commit and with `ingested` (the tag the Build names)
#   3. the wheels and sdists -> the in-cluster PyPI mirror, a browsable index
#      for high-side developers (the build itself reads them from the context)
#
# Usage: transfer/publish.sh <bundle-dir> <ingest-out-dir>
# Needs: oc logged in as a cluster admin with a token, skopeo, buildah, jq.
# The registry credential is that token, written to a file in
# $XDG_RUNTIME_DIR (memory-backed on Linux) and removed on exit.
set -euo pipefail

[[ $# -eq 2 ]] || { echo "usage: $0 <bundle-dir> <ingest-out-dir>" >&2; exit 2; }
BUNDLE=$1
CTX=$2/context
NS=clavis-transfer
INTERNAL=image-registry.openshift-image-registry.svc:5000

die() { echo "ERROR: $*" >&2; exit 1; }
for tool in oc skopeo buildah jq; do command -v "$tool" >/dev/null || die "$tool not found"; done
[[ -f "$BUNDLE/bundle.json" && -d "$CTX/airgap/rpms" ]] || die "run transfer/ingest-bundle.sh first"
oc get namespace "$NS" >/dev/null || die "namespace $NS is missing; apply clavis-gitops infrastructure/"
route=$(oc get route default-route -n openshift-image-registry -o jsonpath='{.spec.host}' 2>/dev/null) ||
  die "no registry route; enable it: oc patch configs.imageregistry.operator.openshift.io/cluster --type merge -p '{\"spec\":{\"defaultRoute\":true}}'"
commit=$(jq -r .commit "$BUNDLE/bundle.json")
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || die "bundle.json has no commit"

tmp=$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/clavis-publish.XXXXXX")
trap 'rm -rf "$tmp"; buildah rm "${ctr:-}" >/dev/null 2>&1 || true' EXIT
chmod 0700 "$tmp"
# Trust the route's certificate through the cluster's public ingress CA bundle.
mkdir "$tmp/certs"
oc get configmap default-ingress-cert -n openshift-config-managed -o jsonpath='{.data.ca-bundle\.crt}' >"$tmp/certs/ingress-ca.crt"
[[ -s "$tmp/certs/ingress-ca.crt" ]] || die "could not read the ingress CA bundle"
oc whoami -t | skopeo login --authfile "$tmp/auth.json" --cert-dir "$tmp/certs" \
  --username "$(oc whoami)" --password-stdin "$route" >/dev/null
S=(--authfile "$tmp/auth.json")

echo "== base images"
while IFS=$'\t' read -r ref dir; do
  digest=${ref##*@}
  name=${dir#images/}
  [[ "$name" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "unsafe image name in bundle.json: $name"
  [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die "image reference in bundle.json is not pinned by digest: $ref"
  # The copy keeps every manifest byte, so the pinned index digest holds. The
  # bundle signature already covered these files; the publisher's sigstore
  # attachments are not pushed (the internal registry does not take them).
  skopeo copy --quiet --all --preserve-digests --remove-signatures "${S[@]}" --dest-cert-dir "$tmp/certs" \
    "dir:$BUNDLE/$dir" "docker://$route/$NS/$name:${digest#sha256:}"
  echo "$INTERNAL/$NS/$name@$digest  (from $ref)"
done < <(jq -r '.images[] | [.ref, .dir] | @tsv' "$BUNDLE/bundle.json")

echo "== source bundle"
ctr=$(buildah from --quiet scratch)
buildah copy --quiet "$ctr" "$CTX/" / >/dev/null
buildah config --label "io.patterncatalyst.clavis.commit=$commit" "$ctr"
img=$(buildah commit --quiet --rm "$ctr" "localhost/clavis-python-source:${commit:0:12}")
ctr=
buildah push --quiet "${S[@]}" --cert-dir "$tmp/certs" --digestfile "$tmp/digest" \
  "$img" "docker://$route/$NS/clavis-python-source:${commit:0:12}"
src_digest=$(cat "$tmp/digest")
skopeo copy --quiet "${S[@]}" --src-cert-dir "$tmp/certs" --dest-cert-dir "$tmp/certs" \
  "docker://$route/$NS/clavis-python-source@$src_digest" "docker://$route/$NS/clavis-python-source:ingested"
buildah rmi "$img" >/dev/null
echo "$INTERNAL/$NS/clavis-python-source@$src_digest  (commit $commit, tagged ingested)"

echo "== PyPI mirror"
# The mirror image has no tar; Python's tarfile with the data filter refuses
# absolute paths, links out of the target and special files.
tar -C "$CTX/airgap/wheels" -cf - . |
  oc exec -i -n clavis-highside deploy/pypi-mirror -- python -c \
    "import sys, tarfile; tarfile.open(fileobj=sys.stdin.buffer, mode='r|').extractall('/data/packages', filter='data')"
echo "$(oc exec -n clavis-highside deploy/pypi-mirror -- python -c "import os; print(len(os.listdir('/data/packages')))") files in the mirror"
