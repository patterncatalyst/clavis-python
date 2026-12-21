# shipwright/

Shipwright v0.20.0 resources for the air-gapped Python build.

| File | Purpose |
|---|---|
| `clusterbuildstrategy-buildah-airgap.yaml` | buildah strategy with the base-image gate (below). Passes `AIRGAP=1` and `UV_FIND_LINKS` build args |
| `build.yaml` | `Build` for this repo; internal Git source, internal registry output |
| `buildrun.yaml` | Example `BuildRun` |

The base-image gate: the strategy checks that its storage starts empty, pulls
only the Build's `approved-base-images` (registry references pinned by digest),
then builds with `--pull=never` and a signature policy that rejects every
transport. buildah refuses any other image named by `FROM`, `COPY --from` or
`RUN --mount from=`, and any image read from a file in the source tree.
`approved-base-images` has no default, so a Build that omits it is rejected.
`tests/test_base_gate.sh` runs the gate with the strategy's pinned buildah image.

The list is only as trustworthy as whoever applies `build.yaml`: the build never
applies its own Build. The clavis-gitops admission policies stop a BuildRun from
overriding the Build's parameters, env, source or output.

How the air-gap constraints are enforced:

- The Containerfile, not the strategy, runs `uv pip install --require-hashes` against a `requirements.txt`
  exported from the committed `uv.lock`. With `AIRGAP=1` it adds `--no-index --find-links
  $UV_FIND_LINKS`, so wheels and sdists come only from the internal mirror and every file is
  hash-checked. A Containerfile that drops those flags still reaches only the
  internal mirror, because the egress policy blocks everything else.
- Base images are referenced by digest. The strategy pulls them from inside the build pod,
  so it uses the step image's `registries.conf`, not the node's mirror settings. An
  air-gapped run needs the approved images mirrored to the internal registry and a
  `registries.conf` that maps `registry.access.redhat.com` to that mirror.
- `cryptography` needs Rust crates from an internal crate mirror (`build-inputs/cargo-config.airgap.toml`, staged to `build/` in the image).
- The build output is consumed by digest, read from `BuildRun.status.output.digest`.

Validation status: the strategy and Build pass server-side validation on OpenShift Local,
and the gate passes its tests in the pinned buildah image. No BuildRun has run on a cluster
yet.
