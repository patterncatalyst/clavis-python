# shipwright/

Shipwright v0.20.0 resources for the air-gapped Python build.

| File | Purpose |
|---|---|
| `clusterbuildstrategy-buildah-airgap.yaml` | buildah strategy; passes `AIRGAP=1` and `UV_FIND_LINKS` build args |
| `build.yaml` | `Build` for this repo; internal Git source, internal registry output |
| `buildrun.yaml` | Example `BuildRun` |

How the air-gap constraints are enforced:

- The Containerfile runs `uv pip install --require-hashes` against a `requirements.txt`
  exported from the committed `uv.lock`. With `AIRGAP=1` it adds `--no-index --find-links
  $UV_FIND_LINKS`, so wheels and sdists come only from the internal mirror and every file is
  hash-checked.
- Base images are referenced by digest. Nodes resolve `registry.access.redhat.com` to the
  internal registry through a `registries.conf` mirror entry.
- `cryptography` needs Rust crates from an internal crate mirror (`build-inputs/cargo-config.airgap.toml`, staged to `build/` in the image).
- The build output is consumed by digest, read from `BuildRun.status.output.digest`.

Validation status: YAML parses locally. CRD schema validation needs a live cluster with the
Shipwright Builds operator (needs-CRC5).
