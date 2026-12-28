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
| `task-syft-sbom.yaml` | Syft CycloneDX SBOM for `image@digest` from the internal registry, pushed beside the image as `<repo>:sha256-<hex>.sbom` with ORAS |
| `task-scan-gate.yaml` | Checks that roxctl matches Central (`ROXCTL_EXPECTED`), then `roxctl image check`; fails the run on a policy violation |
| `task-emit-image.yaml` | Runs only after the gate; re-publishes `IMAGE_URL` / `IMAGE_DIGEST` for Chains to sign |
| `pipeline.yaml` / `pipelinerun.yaml` | Wiring and an example run |

## Air-gap notes

- The Red Hat step images are pinned by digest; mirror them to the internal registry (`oc mirror` v2)
  and point the nodes' `registries.conf` at it. The Syft image is built on the cluster by
  clavis-gitops `tools/build-tools.sh` and named here without a digest; apply this directory
  through clavis-gitops `tools/with-tool-images.sh tekton/ | oc apply -f -`, which adds the
  digest the build recorded.
- The scan gate runs against Scanner V4's vulnerability database as uploaded offline. A result is
  only as current as the last upload. Record the upload date next to each gate result.
- `roxctl image check` exits 0 when no enforced build-stage policy exists, so the gate fails OPEN
  if Central is unconfigured. Enforcement is configured in `clavis-gitops`; treat an enforced
  build-stage policy set to "fail the build" as a hard dependency of signing. An in-pipeline
  preflight that asserts such a policy exists is tracked for a later iteration (needs a live cluster).
- Chains signing and storage are configured in `clavis-gitops`, not here. Chains type-hints signable
  images by matching result names with `HasSuffix "IMAGE_URL"` / `"IMAGE_DIGEST"`, so the build task
  (`await-buildrun`) emits `BUILT_REPO` / `BUILT_SHA` instead, and only the post-gate `emit-image`
  task exposes `IMAGE_URL` / `IMAGE_DIGEST`. An image that fails the scan gate is never signed.
- The pipeline needs RBAC to create and get `BuildRun`s, a Secret `stackrox-roxctl-token`
  (key `token`) and a ConfigMap `stackrox-central-ca` (key `ca.pem`, Central's CA, which
  roxctl verifies TLS against). None is stored in this repo; clavis-gitops
  `stackrox/bootstrap.sh` creates the Secret and the ConfigMap, with one token per lane.
- The optional `registry-auth` workspace is bound to a Secret `clavis-registry-auth`, which the
  Syft and ORAS steps use to read the image and push the SBOM. clavis-gitops
  `infrastructure/registry-auth.sh` creates it from a token for the lane's build ServiceAccount
  (`clavis-builder`). The token expires: re-run the script to rotate it.

## Validation status

Ran on OpenShift Local 4.22.14 in the deny-egress namespace (the clavis site's module 12). The first run's scan gate failed the build on two fixable Important CVEs in the `python-314-minimal` base, so `emit-image` never ran and nothing was signed. After the base bump, the run passed the gate, Chains signed the image, and clavis-gitops `infrastructure/verify-signing.sh` verified the signature and the gated provenance.
