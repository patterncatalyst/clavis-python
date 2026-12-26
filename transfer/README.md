# transfer/ (stub)

Transfer gate for carrying build inputs across the air gap. This directory is a stub: it records the shape of the gate and ships `verify-bundle.sh`, which checks a detached signature over a `SHA256SUMS` manifest and then every checksum. The bundle format, the low-side bundling step, ingest into the mirrors and the tests are not built yet.

## Flow

```
low side (connected)                     gate                 high side (air-gapped)
curate inputs  ->  bundle + checksums  -> verify on ingest -> internal PyPI / crate mirror /
(wheels, sdists,   + detached signature    checksum +          registry, then Shipwright build
 crates, images)                           signature           from the mirror only
```

1. Curate on the low side. Resolve `uv.lock`, download exactly the hashed files it names
   (sdists for `cryptography` and `cffi`, wheels for the rest), `cargo vendor` the crates for
   `cryptography`, and `skopeo copy` the digest-pinned base images (see `docs/SURVEY.md`).
2. Bundle with a `SHA256SUMS` manifest and a detached signature made on the low side.
3. Verify on ingest. The high side checks the signature against a pre-trusted public key and then
   every checksum. Any mismatch rejects the whole bundle.
4. Load the internal PyPI mirror (flat directory served over HTTPS, used as `UV_FIND_LINKS`) and
   the crate mirror, and import images into the internal registry.
5. Build on the high side with `AIRGAP=1` (see `shipwright/`).

## Feeds into the high side

- Internal PyPI (flat mirror) serves wheels and sdists for `uv pip install --no-index --find-links --require-hashes`.
- `oc mirror` v2 moves the pinned container images (base images, buildah, roxctl, ose-cli, and the Syft and ORAS tool images built from clavis-gitops `tools/`) into the internal registry.

## Reference

A single-image mirror script from a sibling supply-chain showroom shows the shape this gate generalises: pre-flight checks, `--dry-run`, pull, tag, push, verify by digest. `verify-bundle.sh` here follows the same conventions.
