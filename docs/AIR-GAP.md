# Air-gap build contract

Production builds pull nothing from the public internet, and their RUN steps have no network.

| Input | Source on the high side | Mechanism |
|---|---|---|
| Base images (by digest) | `clavis-transfer` in the internal registry | `registries.conf` mirror entry per image, digest-only, mounted in the build step |
| Build-stage RPMs | `airgap/rpms` in the build context | `dnf install --disablerepo='*'` with `localpkg_gpgcheck=1` |
| Python wheels and sdists | `airgap/wheels` in the build context | `uv pip install --no-index --find-links /airgap/wheels --require-hashes` |
| Build tools (maturin, setuptools, hatchling, uv) | Same directory | Hash-pinned in `build-inputs/*.txt` (staged to `build/` in the image) |
| Rust crates for `cryptography` | `airgap/vendor` in the build context | `build-inputs/cargo-config.airgap.toml`: vendored directory source, offline |
| Source | OCI source bundle in `clavis-transfer` | Shipwright `source.type: OCI` |

Everything under `airgap/` and the source bundle come from one signed transfer bundle (see `transfer/`). The Containerfile bind-mounts `airgap/` in the steps that use it, so nothing from it lands in an image layer.

Switches: `--build-arg AIRGAP=1` (see `scripts/build-airgap.sh` and `shipwright/`). `UV_FIND_LINKS` defaults to `/airgap/wheels`.

`--require-hashes` makes uv refuse any file whose hash is not in `uv.lock`. `uv.lock` is fully hashed; the Containerfile exports it to a hashed `requirements.txt` at build time. Cargo verifies vendored crates against the `cryptography` sdist's `Cargo.lock`.
