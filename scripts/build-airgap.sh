#!/bin/bash
# Build the image the way the high side does: AIRGAP=1, internal wheel mirror.
# Run from a host whose registries.conf mirrors registry.access.redhat.com to the
# internal registry. Production builds run in Shipwright (see shipwright/).
#
# Usage: scripts/build-airgap.sh <uv-find-links-url> [image-tag]
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "usage: $0 <uv-find-links-url> [image-tag]" >&2
  exit 2
fi
FIND_LINKS="$1"
TAG="${2:-clavis-python:airgap}"
cd "$(dirname "$0")/.."

exec podman build -f Containerfile \
  --build-arg AIRGAP=1 \
  --build-arg "UV_FIND_LINKS=${FIND_LINKS}" \
  -t "$TAG" .
