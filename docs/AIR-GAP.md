# Air-gap build contract

Production builds pull nothing from the public internet.

| Input | Source on the high side | Mechanism |
|---|---|---|
| Base images (by digest) | Internal registry | `registries.conf` mirror for `registry.access.redhat.com`; images carried with `oc mirror` v2 |
| Python wheels and sdists | Internal flat PyPI mirror | `uv pip install --no-index --find-links $UV_FIND_LINKS --require-hashes` |
| Build tools (maturin, setuptools, hatchling, uv) | Same mirror | Hash-pinned in `build-inputs/*.txt` (staged to `build/` in the image) |
| Rust crates for `cryptography` | Internal crate mirror | `build-inputs/cargo-config.airgap.toml` (staged to `build/` in the image) |

Switches: `--build-arg AIRGAP=1 --build-arg UV_FIND_LINKS=<url>` (see `scripts/build-airgap.sh` and `shipwright/`).

`--require-hashes` makes uv refuse any file whose hash is not in `uv.lock`. `uv.lock` is fully hashed; the Containerfile exports it to a hashed `requirements.txt` at build time.

Known gap: the `cryptography` sdist does not vendor its crates, so the Rust build needs the crate mirror. Cargo verifies crates against the sdist's `Cargo.lock` checksums. Curating the crate bundle is part of the transfer gate (r01). Local online builds fetch crates from crates.io.
