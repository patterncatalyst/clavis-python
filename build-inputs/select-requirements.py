"""Print only the named packages' blocks from a hashed requirements.txt.

Used by the Containerfile to build cffi first (cryptography's build needs it),
then everything else. Stdlib only. Usage: select-requirements.py FILE [--exclude] NAME...
"""

import re
import sys
from pathlib import Path


def main() -> int:
    path, rest = sys.argv[1], sys.argv[2:]
    exclude = bool(rest) and rest[0] == "--exclude"
    names = {n.lower() for n in (rest[1:] if exclude else rest)}
    blocks: list[list[str]] = []
    cur: list[str] = []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        if line[:1].isalnum():  # a new requirement starts at column 0
            cur = [line]
            blocks.append(cur)
        elif cur and line.startswith("    --hash"):
            cur.append(line)
    for block in blocks:
        name = re.split(r"[=<>!~; \[]", block[0], maxsplit=1)[0].lower().replace("_", "-")
        if (name in names) != exclude:
            print("\n".join(block))
    return 0


if __name__ == "__main__":
    sys.exit(main())
