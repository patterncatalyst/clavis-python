# clavis-python

The air-gapped, high-side build repo: a FastAPI service built on UBI 10 Python 3.14.

clavis is a reference build for a FIPS OpenShift vulnerability-remediation supply chain. A CVE found in a running image is remediated in a connected (low-side) Java build, carried across an air gap to a Python build on the high side, and delivered to OpenShift through a signed, scanned, GitOps-driven pipeline. The loop closes when the fixed image is running and the scanner confirms it.

This repo is the Python side of clavis. It builds from mirrored inputs with no outbound network access, which is the constraint the supply chain has to satisfy.

The full build plan is in [`clavis-gitops/_plans/r00-plan.md`](https://github.com/patterncatalyst/clavis-gitops/blob/main/_plans/r00-plan.md).

## Layout

| Path | Contents |
|---|---|
| `src/clavis_python/` | FastAPI app: `/health`, `/crypto-selftest`, `/tls-selftest` |
| `Containerfile` | UBI-only multi-stage build; `cryptography` built from source against system OpenSSL |
| `build-inputs/` | Hash-pinned build tools, air-gap cargo config (committed; staged to `build/` in the image, as the bare `build/` is gitignored for output) |
| `observability/` | Local Grafana LGTM (podman compose); see [`docs/OBSERVABILITY.md`](docs/OBSERVABILITY.md) |
| `shipwright/`, `tekton/` | Air-gap build and pipeline manifests |
| `transfer/` | Verified-transfer gate stub (full tooling is r01) |
| `deploy/base/` | Kustomize base, image by digest |
| `docs/` | [`AIR-GAP.md`](docs/AIR-GAP.md), [`FIPS.md`](docs/FIPS.md), [`OBSERVABILITY.md`](docs/OBSERVABILITY.md), [`SURVEY.md`](docs/SURVEY.md) |

Local check: `scripts/verify-local.sh` (builds online, runs the container, probes the endpoints).

## Pinned versions

[`docs/SURVEY.md`](docs/SURVEY.md) records the tool, operator, and base-image pins this build uses.

## License

Code is licensed under the Apache License 2.0; see [LICENSE](LICENSE).
Written content is licensed under CC BY 4.0; see [LICENSE-docs.md](LICENSE-docs.md).
