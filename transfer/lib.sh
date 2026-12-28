# shellcheck shell=bash
# Shared helpers for the transfer scripts. Source it; do not run it.

if command -v sha256sum >/dev/null; then sha() { sha256sum "$@"; }
else sha() { shasum -a 256 "$@"; }; fi

# SHA-256 over every file under <dir>, in a stable order. ingest-bundle.sh
# records it in <out>/.verified; publish.sh recomputes it before pushing.
context_sum() { # <dir>
  (cd "$1" && find . -type f -print | LC_ALL=C sort | while IFS= read -r f; do sha "$f"; done) | sha | cut -c1-64
}

# Name of an image's mirror repository in clavis-transfer: the reference
# without registry host, tag or digest, with "/" as "-"
# (registry.access.redhat.com/ubi10/ubi@sha256:... -> ubi10-ubi). The
# clavis-gitops registries.conf (infrastructure/buildah-airgap.yaml) names the
# same repositories; tests/test_pins.sh checks they agree.
mirror_name() { # <image reference>
  local repo=${1%@*}
  repo=${repo#*/}
  repo=${repo%%:*}
  printf '%s\n' "${repo//\//-}"
}
