# airgap/

Filled by `transfer/ingest-bundle.sh` from a verified transfer bundle. Git holds
only this file.

| Directory | Contents | Used by |
|---|---|---|
| `rpms/` | The build-stage RPM closure (`build-inputs/build-rpms.txt`) | `dnf install --disablerepo='*'` |
| `wheels/` | The wheels and sdists `uv.lock` and `build-inputs/*.txt` name, by hash | `--no-index --find-links /airgap/wheels` |
| `vendor/` | cryptography's Rust crates, from `cargo vendor --locked` | `build-inputs/cargo-config.airgap.toml` |

The Containerfile bind-mounts this directory in the steps that need it, so
nothing here is copied into an image layer.
