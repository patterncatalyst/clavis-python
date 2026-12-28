# shipwright/

Shipwright v0.20.0 resources for the air-gapped Python build.

| File | Purpose |
|---|---|
| `clusterbuildstrategy-buildah-airgap.yaml` | buildah strategy with the base-image gate and no network for RUN steps (below) |
| `build.yaml` | `Build` for this repo: the OCI source bundle in `clavis-transfer` as source, the internal registry as output |
| `buildrun.yaml` | Example `BuildRun` |

The base-image gate: the strategy checks that its storage starts empty, pulls
only the Build's `approved-base-images` (registry references pinned by digest),
then builds with `--pull=never` and a signature policy that rejects every
transport. buildah refuses any other image named by `FROM`, `COPY --from` or
`RUN --mount from=`, and any image read from a file in the source tree.
`approved-base-images` has no default, so a Build that omits it is rejected.

The list is only as trustworthy as whoever applies `build.yaml`: the build never
applies its own Build. The clavis-gitops admission policies stop a BuildRun from
overriding the Build's parameters, env, source or output.

How the air-gap constraints are enforced:

- **No network for RUN steps.** buildah runs `build` inside new user, network
  and mount namespaces (`unshare`) with an identity uid map. Chroot isolation
  cannot take `--network=none`, and its RUN steps share that network namespace,
  which holds only a loopback device. The base-image pulls and the push run
  outside it.
- **Base images** come from `clavis-transfer` through the `registries.conf` that
  clavis-gitops `infrastructure/buildah-airgap.yaml` provides, one digest-only
  mirror entry per image. The step also mounts that file's service CA and the
  `clavis-registry-auth` pull credential. The volumes are not overridable.
- **Everything else** (RPMs, wheels and sdists, crates) is in the source bundle
  under `airgap/`, filled from a verified transfer bundle (`../transfer/`).
- The step pushes the image itself and writes the digest to the
  `shp-image-digest` result. Shipwright's managed push adds a step that runs as
  root with `DAC_OVERRIDE`, which `pipelines-scc` refuses.
- The build output is consumed by digest, read from
  `BuildRun.status.output.digest`. The build TaskRun's result
  `shp-source-default-image-digest` records which source bundle it built.

`tests/test_base_gate.sh` runs the gate block with the strategy's pinned buildah
image, including a RUN step that fails if it can reach the network. It needs
real root, as the build pod has: CI runs it in rootful podman.

Validation status: built on OpenShift Local 4.22.14 from a verified bundle, in
the deny-egress namespace (the clavis site's module 12).
