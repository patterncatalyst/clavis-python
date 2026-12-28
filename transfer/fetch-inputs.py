"""Download exactly the hashed files a set of requirement files names.

Low side only (needs the public index). Reads hashed requirement files
(`uv export` output and build-inputs/*.txt), asks the PyPI JSON API for each
pinned release, and downloads only the files whose SHA-256 is listed: the
sdist for every name given with --sdist, and for everything else the wheels
that install on CPython 3.14, glibc, x86_64. Each download is re-hashed before
it is kept. Stdlib only.

Usage: fetch-inputs.py --dest DIR [--sdist NAME ...] REQUIREMENTS...
"""

import argparse
import hashlib
import json
import re
import sys
import urllib.parse
import urllib.request
from pathlib import Path

INDEX = "https://pypi.org/pypi"
SAFE_NAME = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._+-]*$")
REQ = re.compile(r"^([A-Za-z0-9][A-Za-z0-9._-]*)==([A-Za-z0-9.+!_-]+)")
HASH = re.compile(r"--hash=sha256:([0-9a-f]{64})")


def norm(name: str) -> str:
    return re.sub(r"[-_.]+", "-", name).lower()


def parse(paths: list[str]) -> dict[tuple[str, str], set[str]]:
    """Map (name, version) to the set of allowed sha256 digests."""
    pins: dict[tuple[str, str], set[str]] = {}
    cur = None
    for path in paths:
        for line in Path(path).read_text(encoding="utf-8").splitlines():
            m = REQ.match(line)
            if m:
                cur = (norm(m.group(1)), m.group(2))
                pins.setdefault(cur, set())
            elif line.startswith(" ") and cur:
                pins[cur].update(HASH.findall(line))
            elif line[:1].isalnum():
                sys.exit(f"unpinned requirement in {path}: {line}")
    for pin, hashes in pins.items():
        if not hashes:
            sys.exit(f"{pin[0]}=={pin[1]} has no --hash lines")
    return pins


def wheel_fits(filename: str) -> bool:
    """True for a wheel that installs on CPython 3.14, glibc, x86_64."""
    parts = filename[:-4].split("-")
    if len(parts) not in (5, 6):
        return False
    pys, abis, plats = (p.split(".") for p in parts[-3:])
    plat_ok = any(
        p == "any" or (p.startswith("manylinux") and p.endswith("_x86_64")) for p in plats
    )
    for abi in abis:
        if abi == "none" and ("py3" in pys or "cp314" in pys):
            return plat_ok
        if abi == "cp314" and "cp314" in pys:
            return plat_ok
        if abi == "abi3" and any(re.fullmatch(r"cp3(\d+)", p) and int(p[3:]) <= 14 for p in pys):
            return plat_ok
    return False


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--dest", required=True)
    ap.add_argument("--sdist", action="append", default=[])
    ap.add_argument("requirements", nargs="+")
    args = ap.parse_args()
    dest = Path(args.dest)
    dest.mkdir(parents=True, exist_ok=True)
    sdists = {norm(n) for n in args.sdist}

    for (name, version), allowed in sorted(parse(args.requirements).items()):
        with urllib.request.urlopen(f"{INDEX}/{name}/{version}/json", timeout=60) as r:
            files = json.load(r)["urls"]
        if name in sdists:
            chosen = [f for f in files if f["packagetype"] == "sdist"]
        else:
            chosen = [
                f for f in files if f["packagetype"] == "bdist_wheel" and wheel_fits(f["filename"])
            ]
        chosen = [f for f in chosen if f["digests"]["sha256"] in allowed]
        if not chosen:
            sys.exit(
                f"{name}=={version}: no {'sdist' if name in sdists else 'fitting wheel'} with a locked hash"
            )
        for f in chosen:
            fn = f["filename"]
            if not SAFE_NAME.match(fn) or ".." in fn:
                sys.exit(f"refusing file name {fn!r}")
            url = urllib.parse.urlsplit(f["url"])
            if url.scheme != "https" or url.hostname != "files.pythonhosted.org":
                sys.exit(f"{fn}: refusing download URL {f['url']!r}")
            with urllib.request.urlopen(f["url"], timeout=300) as r:
                data = r.read()
            if hashlib.sha256(data).hexdigest() != f["digests"]["sha256"]:
                sys.exit(f"{fn}: downloaded bytes do not match the locked hash")
            (dest / fn).write_bytes(data)
            print(f"{fn}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
