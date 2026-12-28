# shellcheck shell=bash
# Shared helpers for the transfer scripts. Source it; do not run it. The
# caller defines die() and reject().

# Timestamps compare as strings; the C locale keeps that byte order.
export LC_ALL=C

if command -v sha256sum >/dev/null; then sha() { sha256sum "$@"; }
else sha() { shasum -a 256 "$@"; }; fi

# Absolute form of an existing file's path. verify-bundle.sh works inside the
# bundle directory, where a relative key path would name a file the bundle
# itself supplies.
abspath() { # <file>
  [[ -f "$1" ]] || return 1
  printf '%s/%s\n' "$(cd "$(dirname "$1")" && pwd -P)" "$(basename "$1")"
}

# Name of an image's mirror repository in clavis-transfer: the reference
# without registry host, tag or digest, with "/" as "-"
# (registry.access.redhat.com/ubi10/ubi@sha256:... -> ubi10-ubi). The
# clavis-gitops registries.conf (infrastructure/buildah-airgap.yaml) names the
# same repositories; tests/test_pins.sh checks they agree.
mirror_name() { # <image reference>
  local repo=${1%@*}
  repo=${repo#*/}
  repo=${repo%%:*}
  printf '%s\n' "${repo//\//-}"
}

# A string field of a verified (signed) bundle.json.
bundle_field() { # <bundle-dir> <key>
  sed -n "s/.*\"$2\":\"\\([^\"]*\\)\".*/\\1/p" "$1/bundle.json"
}

# Archive members must stay inside the target directory: no absolute paths, no
# "..", no control character or backslash in a name, nothing but regular files and directories, and
# no setuid, setgid or sticky bits.
check_tar() { # <archive> <required-prefix or "">
  local long names bad
  long=$(tar -tvf "$1") || reject "$1 is not a readable tar archive"
  names=$(tar -tf "$1") || reject "$1 is not a readable tar archive"
  # tar lists control characters escaped with a backslash; a source tree has
  # no backslash in a name, so any backslash marks a name to refuse.
  bad=$(printf '%s\n' "$names" | grep -F '\' | head -3 || true)
  [[ -z "$bad" ]] || reject "$1 holds a member name with a control character or backslash: $bad"
  bad=$(printf '%s\n' "$long" | awk '$1 !~ /^[-d]/ || $1 ~ /[sStT]/' | head -3)
  [[ -z "$bad" ]] || reject "$1 holds a link, special file or setuid bit: $bad"
  bad=$(printf '%s\n' "$names" | grep -E '^/|(^|/)\.\.(/|$)' | head -3 || true)
  [[ -z "$bad" ]] || reject "$1 holds an unsafe path: $bad"
  if [[ -n "$2" ]]; then
    bad=$(printf '%s\n' "$names" | grep -v "^$2" | head -3 || true)
    [[ -z "$bad" ]] || reject "$1 holds a path outside $2: $bad"
  fi
}

# Unpack a verified bundle into a build context: the source tree with
# airgap/rpms, airgap/wheels and airgap/vendor filled in.
unpack_context() { # <verified-bundle-dir> <new context dir>
  check_tar "$1/source.tar" ""
  check_tar "$1/crates.tar" "vendor/"
  mkdir -p "$2"
  # -o: files belong to the user unpacking, not the owner in the archive.
  tar -xof "$1/source.tar" -C "$2"
  [[ -f "$2/airgap/README.md" && ! -L "$2/airgap" ]] || reject "source tree has no airgap/ directory"
  mkdir -p "$2/airgap/rpms" "$2/airgap/wheels"
  cp "$1"/rpms/*.rpm "$2/airgap/rpms/"
  cp "$1"/wheels/* "$2/airgap/wheels/"
  tar -xof "$1/crates.tar" -C "$2/airgap"
}

# Replay guard state: "<created> <commit> <SHA256SUMS hash>" of the last
# accepted bundle. A malformed file fails closed.
STATE=${CLAVIS_TRANSFER_STATE:-$HOME/.local/state/clavis-transfer}
state_re='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z [0-9a-f]{40} [0-9a-f]{64}$'
read_state() { # sets last_created last_commit last_sums; returns 1 if no state yet
  local line
  [[ -e "$STATE/last-accepted" ]] || return 1
  line=$(cat "$STATE/last-accepted")
  [[ "$line" =~ $state_re ]] || die "$STATE/last-accepted is malformed; inspect it before ingesting again"
  # shellcheck disable=SC2034  # read by the caller
  read -r last_created last_commit last_sums <<<"$line"
}
write_state() { # <created> <commit> <sums>
  local tmp
  mkdir -p "$STATE"
  tmp=$(mktemp "$STATE/.last-accepted.XXXXXX")
  printf '%s %s %s\n' "$1" "$2" "$3" >"$tmp"
  mv -f "$tmp" "$STATE/last-accepted"
}
