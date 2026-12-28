# shellcheck shell=bash
# Shared helpers for the transfer scripts. Source it; do not run it.

if command -v sha256sum >/dev/null; then sha() { sha256sum "$@"; }
else sha() { shasum -a 256 "$@"; }; fi

# SHA-256 over every file under <dir>, in a stable order. ingest-bundle.sh
# records it in <out>/.verified; publish.sh recomputes it before pushing.
context_sum() { # <dir>
  (cd "$1" && find . -type f -print | LC_ALL=C sort | while IFS= read -r f; do sha "$f"; done) | sha | cut -c1-64
}
