# tekton/

Tekton (OpenShift Pipelines) v1 resources that sequence the Shipwright build with SBOM and a scan gate.

```
create-buildrun -> await-buildrun -> syft-sbom -> scan-gate
                        |
                        +-> IMAGE_URL / IMAGE_DIGEST  (read by Tekton Chains)
```

| File | Role |
|---|---|
| `task-create-buildrun.yaml` | Creates a `BuildRun` from the `Build`; returns its name |
| `task-await-buildrun.yaml` | Polls the `BuildRun`. Fails on `Succeeded=False`, timeout, an unknown status, or a missing/invalid digest. Emits `IMAGE_URL` and `IMAGE_DIGEST` |
| `task-syft-sbom.yaml` | Syft CycloneDX SBOM for `image@digest` from the internal registry |
| `task-scan-gate.yaml` | `roxctl image check` against Central; fails the run on a policy violation |
| `pipeline.yaml` / `pipelinerun.yaml` | Wiring and an example run |

## Air-gap notes

- All step images are pinned by digest; mirror them to the internal registry (`oc mirror` v2) and
  point the nodes' `registries.conf` at it.
- The scan gate runs against Scanner V4's vulnerability database as uploaded offline. A result is
  only as current as the last upload. Record the upload date next to each gate result.
- Chains signing and storage are configured in `clavis-gitops`, not here. This pipeline only exposes
  the `IMAGE_URL` / `IMAGE_DIGEST` results that Chains needs.
- The pipeline needs RBAC to create and get `BuildRun`s, and a Secret `stackrox-roxctl-token`
  (key `token`). Neither is stored in this repo.

## Validation status

YAML parses locally. Schema validation and execution need OpenShift Pipelines, the Shipwright
Builds operator, and StackRox on a live cluster (needs-CRC5).
