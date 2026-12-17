# tekton/

Tekton (OpenShift Pipelines) v1 resources that sequence the Shipwright build with SBOM and a scan gate.

```
create-buildrun -> await-buildrun -> syft-sbom -> scan-gate -> emit-image
                        |                                           |
                   BUILT_REPO / BUILT_SHA              IMAGE_URL / IMAGE_DIGEST
                   (not signed by Chains)               (read by Tekton Chains)
```

| File | Role |
|---|---|
| `task-create-buildrun.yaml` | Creates a `BuildRun` from the `Build`; returns its name |
| `task-await-buildrun.yaml` | Polls the `BuildRun`. Fails on `Succeeded=False`, timeout, an unknown status, or a missing/invalid digest. Emits `BUILT_REPO` and `BUILT_SHA` (not image-named, so Chains does not sign before the gate) |
| `task-syft-sbom.yaml` | Syft CycloneDX SBOM for `image@digest` from the internal registry |
| `task-scan-gate.yaml` | `roxctl image check` against Central; fails the run on a policy violation |
| `task-emit-image.yaml` | Runs only after the gate; re-publishes `IMAGE_URL` / `IMAGE_DIGEST` for Chains to sign |
| `pipeline.yaml` / `pipelinerun.yaml` | Wiring and an example run |

## Air-gap notes

- All step images are pinned by digest; mirror them to the internal registry (`oc mirror` v2) and
  point the nodes' `registries.conf` at it.
- The scan gate runs against Scanner V4's vulnerability database as uploaded offline. A result is
  only as current as the last upload. Record the upload date next to each gate result.
- `roxctl image check` exits 0 when no enforced build-stage policy exists, so the gate fails OPEN
  if Central is unconfigured. Enforcement is configured in `clavis-gitops` (S9); treat an enforced
  build-stage policy set to "fail the build" as a hard dependency of S8 signing. An in-pipeline
  preflight that asserts such a policy exists is tracked for a later iteration (needs a live cluster).
- Chains signing and storage are configured in `clavis-gitops`, not here. Chains type-hints signable
  images by matching result names with `HasSuffix "IMAGE_URL"` / `"IMAGE_DIGEST"`, so the build task
  (`await-buildrun`) emits `BUILT_REPO` / `BUILT_SHA` instead, and only the post-gate `emit-image`
  task exposes `IMAGE_URL` / `IMAGE_DIGEST`. An image that fails the scan gate is never signed.
- The pipeline needs RBAC to create and get `BuildRun`s, and a Secret `stackrox-roxctl-token`
  (key `token`). Neither is stored in this repo.

## Validation status

YAML parses locally. Schema validation and execution need OpenShift Pipelines, the Shipwright
Builds operator, and StackRox on a live cluster (needs-CRC5).
