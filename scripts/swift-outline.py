#!/usr/bin/env python3
"""Print a simple outline of Swift declarations.

Usage: scripts/swift-outline.py <file.swift> [file2.swift ...]
Output: start_line-end_line | kind | declaration
"""
from __future__ import annotations

import re
import sys
from pathlib import Path

# Rough patterns for top-level / common declarations. Not a full parser.
DECL = re.compile(
    r"^(?:\s*)(?:"
    r"(?:public|internal|fileprivate|private|open|package)?\s*"
    r"(?:final\s+|static\s+|class\s+|mutating\s+|nonmutating\s+)*"
    r"(func|class|struct|enum|protocol|extension|var|let|typealias|actor)"
    r")\s+([^\s{(=]+)"
)

def outline(path: Path) -> None:
    if not path.is_file():
        print(f"not a file: {path}", file=sys.stderr)
        return
    lines = path.read_text(errors="replace").splitlines()
    for i, line in enumerate(lines, 1):
        m = DECL.match(line)
        if m:
            kind = m.group(1)
            name = m.group(2).rstrip(":").split("(")[0]
            # Estimate end as next blank or next decl at same/less indent; simple: just the line
            end = i
            print(f"{i}-{end} | {kind} | {name}")

def main(argv: list[str]) -> int:
    if len(argv) < 2:
        print("usage: swift-outline.py <file.swift> ...", file=sys.stderr)
        return 2
    for arg in argv[1:]:
        outline(Path(arg))
    return 0

if __name__ == "__main__":
    sys.exit(main(sys.argv))
