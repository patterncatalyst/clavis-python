#!/bin/bash
# Build an ingested context the way the high side does: AIRGAP=1 and no
# network for any RUN step. Every RPM, wheel, sdist and crate comes from
# <context>/airgap (filled by transfer/ingest-bundle.sh). The base images must
# already be in local storage or reachable through this host's registries.conf
# mirror. Production builds run in Shipwright (see shipwright/).
#
# Usage: scripts/build-airgap.sh <context-dir> [image-tag]
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <context-dir> [image-tag]" >&2
  exit 2
fi
CONTEXT="$1"
TAG="${2:-clavis-python:airgap}"
[[ -d "$CONTEXT/airgap/rpms" ]] || { echo "ERROR: $CONTEXT has no airgap/rpms; run transfer/ingest-bundle.sh" >&2; exit 1; }

exec podman build --network=none --build-arg AIRGAP=1 -f "$CONTEXT/Containerfile" -t "$TAG" "$CONTEXT"
