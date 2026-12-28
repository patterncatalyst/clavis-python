# transfer/

The transfer gate carries every input of the high-side build across the air gap in one signed bundle. The high side verifies the whole bundle before it unpacks anything, and the build reads nothing else.

## Flow

```
low side (connected)            gate                     high side (air-gapped)
make-bundle.sh            ->    ingest-bundle.sh    ->   publish.sh                ->  Shipwright build
source, wheels, RPMs,           signature, paths,        base images + OCI source      hermetic, from
crates, base images,            completeness,            bundle to clavis-transfer,    the source bundle
SHA256SUMS + signature          every checksum,          wheels to the PyPI mirror
                                replay guard
```

| Script | Side | What it does |
|---|---|---|
| `transfer-key.sh <dir>` | low | Creates the ECDSA P-256 signing key. The public half is installed on the ingest host ahead of time, through a channel other than the bundle |
| `make-bundle.sh <out> <key>` | low | Builds the bundle from a clean checkout (below) |
| `fetch-inputs.py` | low | Downloads exactly the hashed files `uv.lock` and `build-inputs/*.txt` name; `make-bundle.sh` calls it |
| `verify-bundle.sh <bundle> <pub>` | high | Verifies the signature over `SHA256SUMS`, refuses unsafe or duplicate paths, refuses any file not listed and any symlink or special file, checks every checksum, then checks that `bundle.json` names the trusted key |
| `ingest-bundle.sh <bundle> <pub> <out>` | high | Copies the bundle into `<out>/bundle` (`<out>` is mode 0700) and verifies that copy, refuses a bundle older than the last one accepted, refuses archive members that are links, setuid files or leave the target, unpacks `<out>/context` with `airgap/{rpms,wheels,vendor}`, and records both in `<out>/.verified` |
| `publish.sh <out> <pub>` | high | Requires `<out>` to be a 0700 directory you own, re-verifies `<out>/bundle`, refuses any bundle but the last one accepted, unpacks the context again from that bundle, checks each image directory holds the digest `bundle.json` claims, then pushes the base images and the context as an OCI source bundle to `clavis-transfer` and loads the wheels into the PyPI mirror |
| `lib.sh` | both | Shared helpers: checksum command, absolute key path, tar checks and unpacking, mirror names, replay state |

## The bundle

| Path | Contents |
|---|---|
| `source.tar` | `git archive` of the commit |
| `wheels/` | sdists for `cffi` and `cryptography`, CPython 3.14 x86_64 wheels for the rest, each matching a locked hash |
| `rpms/` | The closure of `build-inputs/build-rpms.txt`, resolved inside the pinned build base |
| `crates.tar` | `cargo vendor --locked` of the `cryptography` sdist's `Cargo.lock` |
| `images/<name>/` | Each `FROM` image with every architecture, so the pinned index digest survives |
| `bundle.json` | Commit, creation time, `key_id` (SHA-256 of the signing public key, DER), image references |
| `SHA256SUMS`, `SHA256SUMS.sig` | Checksums of every file, and the signature over them |

Three checks overlap on the high side. The bundle signature covers every byte. `uv` checks each wheel against `uv.lock` (`--require-hashes`), cargo checks each crate against `Cargo.lock`, and `dnf` checks each RPM against the Red Hat release key in the base image.

Every step after verification reads the private copy in `<out>/bundle`, never the transfer media, so a file swapped on the media after the check cannot reach the build. A bundle path that is a symlink is resolved before the copy, and the public key's path is resolved before any script looks inside the bundle, so a key file shipped in the bundle cannot stand in for the trusted one.

## Keys, replay and rotation

- **Replay.** `ingest-bundle.sh` records the accepted bundle's creation time, commit and `SHA256SUMS` hash in `$CLAVIS_TRANSFER_STATE/last-accepted` (default `~/.local/state/clavis-transfer`). A different bundle created at or before that time is refused, so an older, validly signed bundle that pins vulnerable inputs cannot be replayed. The same bundle may be ingested again. `publish.sh` publishes only the last accepted bundle. The record is written atomically, and a damaged record stops ingest rather than letting every bundle through.
- **Rotation.** Create a new key with `transfer-key.sh`, carry the new public key to the ingest host out of band, and sign the next bundle with it. Bundles signed with the old key then fail verification; `key_id` in the rejection names the key that signed them.
- **Revocation.** Remove the old public key from the ingest host. There is no revocation list: the ingest host trusts exactly the public key it is given.

## Tests

`tests/test_transfer.sh` builds a small signed bundle with a throwaway key and checks that the untouched bundle passes and that each tampering fails: a changed file, an extra file, a removed file, a symlink, a re-signature with another key, a `..` path, a duplicate line, a missing key id, a decoy key reached through a relative key path, a replayed older bundle, a damaged replay record, a bundle reached through a symlink, and archive members that are links, setuid files, `..` paths or outside `vendor/`. A rejection counts only when the script names the reason of the check under test, so removing any one check fails the suite. CI runs it.
