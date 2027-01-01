#!/usr/bin/env python3
"""XCTest gate for Grok Build and GitHub Copilot.

PreToolUse denies an edit under Sources/**/*.swift unless a current XCTest
run failed and the worktree has a test change. Stop / agentStop refuses to
end the turn while those production edits are not covered by a full green suite.

State is .grok/tdd-state.json (not committed). See docs/TDD.md.

Set TDD_GUARD_FORMAT=copilot so PreToolUse emits permissionDecision JSON.
"""

from __future__ import annotations

import hashlib
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

# Linux swift test prints "Test Case 'Type.method' failed".
# Apple's runner prints "Test Case '-[Type method]' failed".
FAIL_CASE = re.compile(r"Test Case '(?:-\[(.+?)\]|(.+?))' failed")
# The bundle summary is last. A skipped test inserts "N tests skipped and"
# before the failure count, which the per-suite lines do not.
EXECUTED = re.compile(
    r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?"
)
COMPILE_ERROR = re.compile(r"Tests/.*\.swift:\d+:\d+: error:")
SWIFT_FAIL = re.compile(r"✘ Test (\S+)")
SWIFT_RUN = re.compile(r"Test run with (\d+) tests?")
DIAGNOSTIC = re.compile(r"([^\s:]+\.(?:swift)):(\d+):(\d+): error:")
FD_TO_FD = re.compile(r"\d*>&+\d*")
FILE_WRITE = re.compile(r">>|(?<![&\d])>|tee\b|sed\s+-[^;&|\n]*\bi|perl\s+-[^;&|\n]*\bi")
SOURCE_TOKEN = re.compile(r"(?:mpeg-stream-edit/)?Sources/[^\s'\"|;]+?\.swift")


def repo_root() -> Path:
    override = os.environ.get("TDD_GUARD_ROOT")
    if override:
        return Path(override).resolve()
    return Path(__file__).resolve().parents[1]


def state_path(root: Path) -> Path:
    return root / ".grok" / "tdd-state.json"


def emit(payload: dict, code: int) -> int:
    json.dump(payload, sys.stdout)
    sys.stdout.write("\n")
    return code


def _copilot() -> bool:
    return os.environ.get("TDD_GUARD_FORMAT", "").lower() == "copilot"


def allow() -> int:
    if _copilot():
        return emit({"permissionDecision": "allow"}, 0)
    return emit({"decision": "allow"}, 0)


def deny(reason: str) -> int:
    if _copilot():
        return emit({"permissionDecision": "deny", "permissionDecisionReason": reason}, 2)
    return emit({"decision": "deny", "reason": reason}, 2)


def block(reason: str) -> int:
    # Copilot agentStop uses the same "decision": "block" shape as Grok Stop.
    return emit({"decision": "block", "reason": reason}, 2)


def tree_hash(directory: Path) -> str:
    digest = hashlib.sha256()
    if directory.is_dir():
        files = sorted(
            path for path in directory.rglob("*.swift") if path.is_file()
        )
        for path in files:
            rel = path.relative_to(directory).as_posix()
            digest.update(rel.encode())
            digest.update(b"\0")
            digest.update(path.read_bytes())
            digest.update(b"\0")
    return digest.hexdigest()
