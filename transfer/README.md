# transfer/

The transfer gate carries every input of the high-side build across the air gap in one signed bundle. The high side verifies the whole bundle before it unpacks anything, and the build reads nothing else.

## Flow

```
low side (connected)            gate                     high side (air-gapped)
make-bundle.sh            ->    ingest-bundle.sh    ->   publish.sh                ->  Shipwright build
source, wheels, RPMs,           signature, paths,        base images + OCI source      hermetic, from
crates, base images,            completeness,            bundle to clavis-transfer,    the source bundle
SHA256SUMS + signature          every checksum           wheels to the PyPI mirror
```

| Script | Side | What it does |
|---|---|---|
| `transfer-key.sh <dir>` | low | Creates the ECDSA P-256 signing key. The public half is installed on the ingest host ahead of time, through a channel other than the bundle |
| `make-bundle.sh <out> <key>` | low | Builds the bundle from a clean checkout (below) |
| `fetch-inputs.py` | low | Downloads exactly the hashed files `uv.lock` and `build-inputs/*.txt` name; `make-bundle.sh` calls it |
| `verify-bundle.sh <bundle> <pub>` | high | Verifies the signature over `SHA256SUMS`, refuses unsafe or duplicate paths, refuses any file not listed and any symlink or special file, then checks every checksum |
| `ingest-bundle.sh <bundle> <pub> <out>` | high | Runs `verify-bundle.sh`, refuses archive members that are links or leave the target, then unpacks `<out>/context` with `airgap/{rpms,wheels,vendor}` |
| `publish.sh <bundle> <out>` | high | Pushes the base images by digest and the context as an OCI source bundle to `clavis-transfer`, and loads the wheels into the PyPI mirror |

## The bundle

| Path | Contents |
|---|---|
| `source.tar` | `git archive` of the commit |
| `wheels/` | sdists for `cffi` and `cryptography`, CPython 3.14 x86_64 wheels for the rest, each matching a locked hash |
| `rpms/` | The closure of `build-inputs/build-rpms.txt`, resolved inside the pinned build base |
| `crates.tar` | `cargo vendor --locked` of the `cryptography` sdist's `Cargo.lock` |
| `images/<name>/` | Each `FROM` image with every architecture, so the pinned index digest survives |
| `bundle.json` | Commit, creation time, image references |
| `SHA256SUMS`, `SHA256SUMS.sig` | Checksums of every file, and the signature over them |

Three checks overlap on the high side. The bundle signature covers every byte. `uv` checks each wheel against `uv.lock` (`--require-hashes`), cargo checks each crate against `Cargo.lock`, and `dnf` checks each RPM against the Red Hat release key in the base image.

## Tests

`tests/test_transfer.sh` builds a small signed bundle with a throwaway key and checks that the untouched bundle passes and that each tampering fails: a changed file, an extra file, a removed file, a symlink, a re-signature with another key, a `..` path, and archive members that are links or leave `vendor/`. A rejection counts only when the script names the reason. CI runs it.
