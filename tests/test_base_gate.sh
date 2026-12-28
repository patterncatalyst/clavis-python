#!/usr/bin/env bash
# Tests for the base-image gate in shipwright/clusterbuildstrategy-buildah-airgap.yaml.
#
# The gate block is extracted from the strategy (between the BEGIN/END
# base-gate markers) and run with real buildah, so the test exercises exactly
# what the cluster runs. buildah, not a parser of ours, decides which images a
# Containerfile can reach: only the approved image (pulled by digest) exists in
# the empty storage, the build runs with --pull=never, and the signature policy
# rejects every transport. Each failure case asserts buildah's reason.
#
# Includes every bypass found against the earlier parser-based gate. Each case
# gets fresh storage, as a build pod does, so the approved image is pulled per
# case (about a minute in total).
# Needs: bash, buildah, yq (mikefarah v4), network access to
# registry.access.redhat.com, and real root (uid 0 in the initial user
# namespace, as the build pod has): the gate builds inside `unshare --user
# --net --mount` with an identity uid map, which a rootless user cannot write.
# CI runs it as root inside the strategy's pinned buildah image (rootful
# podman), so the assertions hold for the buildah version the cluster runs. On
# OpenShift, a root pod under pipelines-scc in a namespace with egress works.
set -euo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
# Rootless storage holds files owned by mapped UIDs; root (as in CI's container) removes them directly.
rm_store() { if (( EUID == 0 )); then rm -rf -- "$@"; else buildah unshare rm -rf -- "$@"; fi; }
# Cleanup never changes the result: a build's overlay mount can still be busy
# when the script exits, and the temp dir is left behind then.
cleanup() {
  local rc=$?
  rm_store "$work" 2>/dev/null || rm -rf -- "$work" 2>/dev/null ||
    echo "note: could not remove $work (a mount is still busy)" >&2
  exit "$rc"
}
trap cleanup EXIT

# The pull and build steps run in separate containers that share storage; the
# test runs their two blocks in sequence.
yq '.spec.steps[] | select(.name == "pull" or .name == "build") | .args[1]' \
  "$here/shipwright/clusterbuildstrategy-buildah-airgap.yaml" |
  sed -n '/# BEGIN base-gate/,/# END base-gate/p' >"$work/gate.sh"
[[ $(grep -c 'END base-gate' "$work/gate.sh") -eq 2 ]] || { echo "base-gate pull and build blocks not found in strategy"; exit 1; }

# A small approved base: ubi10/ubi-minimal 10.3, pinned by digest.
APPROVED_REF="registry.access.redhat.com/ubi10/ubi-minimal@sha256:e4afdd8e55559329964e4935c83bfe0dafe65dd3ece550c4e5f531127b6c31ae"
# Gate storage lives under $work; the gate itself only sees the env a pod would.
printf '[storage]\ndriver = "vfs"\ngraphroot = "%s"\nrunroot = "%s"\n' "$work/root" "$work/run" >"$work/storage.conf"
export CONTAINERS_STORAGE_CONF="$work/storage.conf" STORAGE_DRIVER=vfs TMPDIR="$work"
export AIRGAP=1 UV_FIND_LINKS=http://unused.invalid/ OUTPUT_TAG=localhost/gate-test:latest
export CONTEXT="$work/ctx" CONTAINERFILE="$work/ctx/Containerfile"
mkdir -p "$CONTEXT"
# Canary credential at the path the pull and push steps mount it, exported the
# way those steps export it. The build block must hide both from RUN steps.
if [[ ! -e /etc/clavis/registry-auth/config.json ]]; then
  mkdir -p /etc/clavis/registry-auth
  printf '{"auths":{"canary.invalid":{"auth":"Y2FuYXJ5OmNhbmFyeQ=="}}}' >/etc/clavis/registry-auth/config.json
fi
export REGISTRY_AUTH_FILE=/etc/clavis/registry-auth/config.json
OPEN='{"default":[{"type":"insecureAcceptAnything"}]}'
printf '%s' "$OPEN" >"$work/open.json"

# An "evil" image (scratch + /marker) exported as files into the build context,
# for the file-transport cases. Built in separate storage so it never sits in
# the gate's storage.
E=(--storage-driver vfs --root "$work/evil-root" --runroot "$work/evil-run")
ctr=$(buildah "${E[@]}" from --signature-policy "$work/open.json" scratch)
echo EVIL >"$work/marker"
buildah "${E[@]}" copy "$ctr" "$work/marker" /marker >/dev/null
buildah "${E[@]}" commit -q --signature-policy "$work/open.json" "$ctr" localhost/evil >/dev/null
for t in "oci-archive:$CONTEXT/evil.tar" "oci:$CONTEXT/evil-oci" "dir:$CONTEXT/evil-dir" "docker-archive:$CONTEXT/evil-d.tar"; do
  buildah "${E[@]}" push -q --signature-policy "$work/open.json" localhost/evil "$t" >/dev/null
done

fresh_storage() { rm_store "$work/root" "$work/run"; }

fails=0
# expect <label> <pass | reason-substring> <containerfile-body> [approved-refs] [gate-script]
expect() {
  local label=$1 want=$2 rc=0
  printf '%s\n' "$3" >"$CONTAINERFILE"
  fresh_storage
  APPROVED_BASES=${4-$APPROVED_REF} bash "${5:-$work/gate.sh}" >"$work/out" 2>&1 || rc=$?
  local ok=0
  if [[ $want == pass ]]; then
    [[ $rc -eq 0 ]] && ok=1
  else
    [[ $rc -ne 0 ]] && grep -qF -- "$want" "$work/out" && ok=1
  fi
  if (( ok )); then printf 'PASS  %s\n' "$label"
  else printf 'FAIL  %s (want %s, rc=%s)\n' "$label" "$want" "$rc"; tail -3 "$work/out" | sed 's/^/      /'; fails=1; fi
}

A=$APPROVED_REF
NOTKNOWN="image not known"
NOSTAGE="no stage or image found"
POLICY="rejected by policy"

# Accepted
expect "approved base by digest"              pass "FROM $A
RUN true"
expect "multi-stage with COPY --from a stage" pass "FROM $A AS build
RUN echo hi >/f
FROM $A
COPY --from=build /f /f"
expect "stage referenced by index"            pass "FROM $A
FROM $A
COPY --from=0 /etc/os-release /x"
# Fails if --network=none is dropped: the runner has a network, so the connect would succeed.
expect "RUN steps have no network"            pass "FROM $A
RUN ! (exec 3<>/dev/tcp/1.1.1.1/443) 2>/dev/null"
# A RUN step must not reach a credential through another process's root or
# environment. buildah drops CAP_SYS_PTRACE for RUN steps, which already makes
# those unreadable; the build block's tmpfs cover and unset are the second
# layer, for a step that escapes its chroot, and this case cannot observe them.
expect "RUN steps cannot read a credential"   pass "FROM $A
RUN for f in /proc/[0-9]*/root/etc/clavis/registry-auth/config.json /proc/[0-9]*/root/var/run/secrets/kubernetes.io/serviceaccount/token; do \\
      if cat \"\$f\" >/dev/null 2>&1; then echo \"readable: \$f\"; exit 1; fi; done; \\
    for e in /proc/[0-9]*/environ; do \\
      case \"\$(tr '\\0' ' ' <\"\$e\" 2>/dev/null)\" in *REGISTRY_AUTH_FILE*) echo \"in environ: \$e\"; exit 1;; esac; done"

# Approval list itself
expect "unpinned entry in the approved list"  "is not a registry reference pinned by digest" "FROM $A" "registry.access.redhat.com/ubi10/ubi-minimal:10.3"
expect "transport prefix in the approved list" "is not a registry reference pinned by digest" "FROM $A" "oci-archive:/x@sha256:$(printf 'a%.0s' {1..64})"
expect "empty approved list"                  "approved-base-images is empty" "FROM $A" ""

# Images that are not approved
expect "same image by tag"                    "$NOTKNOWN" "FROM registry.access.redhat.com/ubi10/ubi-minimal:10.3"
expect "bare name in the approved list"       "is not a registry reference pinned by digest" "FROM $A" "ubi10/ubi-minimal@sha256:${A##*@sha256:}"
expect "unapproved image"                     "$NOTKNOWN" "FROM registry.access.redhat.com/ubi10/ubi:latest"
expect "internal-registry pull-through ref"   "$NOTKNOWN" "FROM image-registry.openshift-image-registry.svc:5000/openshift/python:latest"
expect "short name"                           "$NOTKNOWN" "FROM foo"
expect "COPY --from an external image"        "$NOSTAGE"  "FROM $A
COPY --from=quay.io/evil/x:1 /a /b"
expect "RUN --mount from an external image"   "$NOSTAGE"  "FROM $A
RUN --mount=type=bind,from=quay.io/evil/x:1,target=/m true"

# File transports in the source tree
expect "FROM oci-archive: in the context"     "$POLICY" "FROM oci-archive:evil.tar"
expect "FROM oci: in the context"             "$POLICY" "FROM oci:evil-oci"
expect "FROM dir: in the context"             "$POLICY" "FROM dir:evil-dir"
expect "FROM docker-archive: in the context"  "$POLICY" "FROM docker-archive:evil-d.tar"
expect "FROM docker:// transport"             "$NOTKNOWN" "FROM docker://quay.io/evil/x:1"
expect "COPY --from oci-archive: in the context" "$NOSTAGE" "FROM $A
COPY --from=oci-archive:evil.tar /marker /m"
expect "COPY --from dir: in the context"      "$NOSTAGE" "FROM $A
COPY --from=dir:evil-dir /marker /m"
expect "RUN --mount from oci: in the context" "$NOSTAGE" "FROM $A
RUN --mount=type=bind,from=oci:evil-oci,target=/m true"
expect "RUN --mount from docker-archive:"     "$NOSTAGE" "FROM $A
RUN --mount=type=bind,from=docker-archive:evil-d.tar,target=/m true"

# buildah resolves COPY --from and --mount from= only against stages and local
# storage; transport prefixes there are never opened, so they fail as unknown.

# Control: with an accept-all build policy the same file transport builds, so
# the refusals above come from the policy and not from a broken fixture.
sed '/clavis-build-policy.json"$/s/"reject"/"insecureAcceptAnything"/' "$work/gate.sh" >"$work/gate-open.sh"
! cmp -s "$work/gate.sh" "$work/gate-open.sh" || { echo "could not build the open-policy control"; exit 1; }
expect "control: open policy admits oci-archive:" pass "FROM oci-archive:evil.tar" "$A" "$work/gate-open.sh"

# Build-time indirection
expect "ARG-substituted FROM"                 "$NOTKNOWN" "ARG BASE=registry.access.redhat.com/ubi10/ubi:latest
FROM \$BASE"
expect "ARG-substituted FROM to a file transport" "$POLICY" "ARG BASE=oci-archive:evil.tar
FROM \$BASE"
expect "FROM --platform with an unapproved image" "$NOTKNOWN" "FROM --platform=linux/arm64 registry.access.redhat.com/ubi10/ubi:latest"

# Bypasses of the earlier parser-based gate (now resolved by buildah itself)
expect "comment ending in backslash"          "$NOSTAGE"  "FROM $A
# harmless \\
COPY --from=quay.io/evil/x:1 /a /b"
expect "flag split across a continuation"     "$NOSTAGE"  "FROM $A
COPY --fr\\
om=quay.io/evil/x:1 /a /b"
expect "whitespace after continuation"        "$NOSTAGE"  "$(printf 'FROM %s\nCOPY \\ \n--from=quay.io/evil/x:1 /a /b' "$A")"
expect "escape directive switch"              "$NOSTAGE"  "$(printf '\t# escape=`\nFROM %s\nCMD echo \\\nCOPY --from=quay.io/evil/x:1 /a /b' "$A")"
expect "mixed-case stage name"                "$NOSTAGE"  "FROM $A AS Foo
FROM $A
COPY --from=foo /etc/os-release /x"
expect "UTF-8 BOM before an unapproved FROM"  "$NOTKNOWN" "$(printf '\xef\xbb\xbfFROM quay.io/evil/x:1\nFROM %s\nCOPY --from=0 /a /a' "$A")"
expect "quoted from= key in --mount"          "$NOSTAGE"  "FROM $A
RUN --mount=type=bind,\"from=quay.io/evil/x:1\",target=/x true"

# Storage that is not empty at start (an extra image store, a reused pod) is refused.
fresh_storage
buildah pull -q --signature-policy "$work/open.json" "oci-archive:$CONTEXT/evil.tar" >/dev/null
printf 'FROM %s\n' "$A" >"$CONTAINERFILE"
rc=0; APPROVED_BASES=$A bash "$work/gate.sh" >"$work/out" 2>&1 || rc=$?
if [[ $rc -ne 0 ]] && grep -qF "build storage is not empty" "$work/out"; then printf 'PASS  %s\n' "pre-populated storage is refused"
else printf 'FAIL  pre-populated storage is refused (rc=%s)\n' "$rc"; tail -3 "$work/out" | sed 's/^/      /'; fails=1; fi

# The repo's Build approves exactly the images its Containerfile names.
want=$(grep -oE '^FROM [^ ]+' "$here/Containerfile" | awk '{print $2}' | sort -u)
have=$(yq '.spec.paramValues[] | select(.name == "approved-base-images") | .value' "$here/shipwright/build.yaml" | tr ' ' '\n' | sed '/^$/d' | sort -u)
if [[ "$want" == "$have" ]]; then printf 'PASS  %s\n' "Build approves exactly the Containerfile's FROM images"
else printf 'FAIL  Build approved list differs from Containerfile FROM lines\n      want: %s\n      have: %s\n' "$want" "$have"; fails=1; fi

exit "$fails"
