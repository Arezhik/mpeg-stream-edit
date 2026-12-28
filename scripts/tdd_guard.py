#!/usr/bin/env python3
"""XCTest gate for Grok Build.

PreToolUse denies an edit under Sources/**/*.swift unless a current XCTest
run failed and the worktree has a test change. Stop refuses to end the turn
while those production edits are not covered by a full green suite.

State is .grok/tdd-state.json (not committed). See docs/TDD.md.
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


def allow() -> int:
    return emit({"decision": "allow"}, 0)


def deny(reason: str) -> int:
    return emit({"decision": "deny", "reason": reason}, 2)


def block(reason: str) -> int:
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


def load_state(root: Path) -> dict | None:
    path = state_path(root)
    try:
        data = json.loads(path.read_text())
    except (OSError, json.JSONDecodeError):
        return None
    if not isinstance(data, dict):
        return None
    return data


def write_state(root: Path, state: dict) -> None:
    path = state_path(root)
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(state, indent=2) + "\n")
    tmp.replace(path)


def failing_test_names(text: str) -> list[str]:
    """Apple '-[Type method]', Linux 'Type.method', or Swift Testing '✘ Test Name'."""
    names: list[str] = []
    for apple, linux in FAIL_CASE.findall(text):
        name = apple or linux
        if name:
            names.append(name)
    for name in SWIFT_FAIL.findall(text):
        if name and name != "run":
            names.append(name)
    return names

def executed_count(text: str) -> int | None:
    """Last XCTest 'Executed N' plus last Swift Testing 'Test run with N'. 0 is valid."""
    xc = [int(m.group(1)) for m in EXECUTED.finditer(text)]
    st = [int(m.group(1)) for m in SWIFT_RUN.finditer(text)]
    if not xc and not st:
        return None
    total = 0
    if xc:
        total += xc[-1]
    if st:
        total += st[-1]
    return total


def diagnostic_kinds(text: str) -> dict[str, list[str]]:
    """Classify compile diagnostics into tests / sources / manifest."""
    kinds: dict[str, list[str]] = {"tests": [], "sources": [], "manifest": []}
    for match in DIAGNOSTIC.finditer(text):
        raw = match.group(1).replace("\\", "/")
        location = f"{raw}:{match.group(2)}:{match.group(3)}"
        if raw.endswith("Package.swift") or "/Package.swift" in raw:
            bucket = "manifest"
        elif raw.startswith("Tests/") or "/Tests/" in f"/{raw}":
            bucket = "tests"
        elif raw.startswith("Sources/") or "/Sources/" in f"/{raw}":
            bucket = "sources"
        else:
            continue
        if location not in kinds[bucket]:
            kinds[bucket].append(location)
    return kinds



def parse_xctest(text: str) -> dict | None:
    # swift test prints one summary per target; the last is the suite total.
    matches = list(EXECUTED.finditer(text))
    if not matches:
        return None
    # The first suite can pass while a later one fails. The last summary is the run.
    match = matches[-1]
    failed = int(match.group(3))
    names = failing_test_names(text)
    if failed and not names:
        names = [f"(unnamed:{failed})"]
    return {"total": int(match.group(1)), "failed": failed, "names": names}


def tests_compile_red(root: Path, log: str, exit_code: int) -> list[str] | None:
    """Red for a Tests/ compile error when Tests/ has uncommitted edits.

    A Sources/-only diagnostic, a clean Tests/ tree, and exit code 0 stay unset.
    """
    if exit_code == 0:
        return None
    locations: list[str] = []
    for match in COMPILE_ERROR.finditer(log):
        location = match.group(0).split(": error:", 1)[0].strip()
        if location and location not in locations:
            locations.append(location)
    if not locations:
        return None
    # Staged, unstaged, and untracked Tests/**/*.swift all count.
    if not git_swift(root, "Tests"):
        return None
    return locations or ["(compile-error)"]


def git_swift(root: Path, prefix: str) -> list[str]:
    try:
        out = subprocess.run(
            ["git", "-C", str(root), "status", "--porcelain", "--", prefix],
            check=False,
            capture_output=True,
            text=True,
            timeout=5,
        )
    except (OSError, subprocess.TimeoutExpired):
        return []
    if out.returncode != 0:
        return []
    found: list[str] = []
    for line in out.stdout.splitlines():
        if len(line) < 4:
            continue
        path = line[3:]
        if " -> " in path:
            path = path.split(" -> ", 1)[1]
        path = path.strip().strip('"')
        if path.endswith(".swift"):
            found.append(path)
    return found


def record(root: Path, log: str, exit_code: int, full_suite: bool) -> dict:
    """Record Red/Green/partial/none. 0 executed tests records neither Red nor Green.
    Sources/ or Package.swift compile errors do not advance state.
    """
    now = datetime.now(timezone.utc).isoformat()
    names = failing_test_names(log)
    executed = executed_count(log)
    kinds = diagnostic_kinds(log)
    has_test_fail = bool(names)
    has_test_compile = bool(kinds["tests"])
    has_source_compile = bool(kinds["sources"] or kinds["manifest"])

    # Sources/ or Package.swift compile error, with no test failure and no Tests/ error,
    # does not advance state. Check this before the zero-executed rule.
    if exit_code != 0 and has_source_compile and not has_test_fail and not has_test_compile:
        state = {
            "phase": "none",
            "failing": [],
            "testTreeHash": tree_hash(root / "Tests"),
            "productionTreeHash": tree_hash(root / "Sources"),
            "fullSuite": False,
            "exitCode": exit_code,
            "recordedAt": now,
            "note": "Sources/ or Package.swift compile error; state not advanced",
            "executed": executed if executed is not None else 0,
        }
        write_state(root, state)
        return state

    # Zero executed tests (and no Tests/ compile error) records neither Red nor Green.
    if (executed is None or executed == 0) and not has_test_compile:
        state = {
            "phase": "none",
            "failing": [],
            "testTreeHash": tree_hash(root / "Tests"),
            "productionTreeHash": tree_hash(root / "Sources"),
            "fullSuite": False,
            "exitCode": exit_code,
            "recordedAt": now,
            "note": "0 executed tests; recorded neither Red nor Green",
            "executed": executed if executed is not None else 0,
        }
        write_state(root, state)
        return state

    # Compile error under Tests/ is Red when Tests/ is dirty (existing rule).
    if has_test_compile and not has_test_fail and exit_code != 0:
        if git_swift(root, "Tests"):
            state = {
                "phase": "red",
                "failing": kinds["tests"] or ["(compile-error)"],
                "testTreeHash": tree_hash(root / "Tests"),
                "productionTreeHash": tree_hash(root / "Sources"),
                "fullSuite": full_suite,
                "exitCode": exit_code,
                "recordedAt": now,
                "note": "Tests/ compile error",
                "executed": executed if executed is not None else 0,
            }
            write_state(root, state)
            return state

    # Test failure is Red.
    if exit_code != 0 and has_test_fail:
        state = {
            "phase": "red",
            "failing": names,
            "testTreeHash": tree_hash(root / "Tests"),
            "productionTreeHash": tree_hash(root / "Sources"),
            "fullSuite": full_suite,
            "exitCode": exit_code,
            "recordedAt": now,
            "executed": executed if executed is not None else 0,
        }
        write_state(root, state)
        return state

    # Green only for full suite, exit 0, executed > 0, no failures.
    if exit_code == 0 and full_suite and executed is not None and executed > 0 and not has_test_fail:
        state = {
            "phase": "green",
            "failing": [],
            "testTreeHash": tree_hash(root / "Tests"),
            "productionTreeHash": tree_hash(root / "Sources"),
            "fullSuite": True,
            "exitCode": exit_code,
            "recordedAt": now,
            "executed": executed,
        }
        write_state(root, state)
        return state

    # Filtered pass is partial.
    if exit_code == 0 and not full_suite and executed is not None and executed > 0 and not has_test_fail:
        state = {
            "phase": "partial",
            "failing": [],
            "testTreeHash": tree_hash(root / "Tests"),
            "productionTreeHash": tree_hash(root / "Sources"),
            "fullSuite": False,
            "exitCode": exit_code,
            "recordedAt": now,
            "note": "filtered run passed; full suite has not",
            "executed": executed,
        }
        write_state(root, state)
        return state

    # Fallback: none
    state = {
        "phase": "none",
        "failing": [],
        "testTreeHash": tree_hash(root / "Tests"),
        "productionTreeHash": tree_hash(root / "Sources"),
        "fullSuite": False,
        "exitCode": exit_code,
        "recordedAt": now,
        "note": "run was not a recordable Red or Green",
        "executed": executed if executed is not None else 0,
    }
    write_state(root, state)
    return state



def red_reason(root: Path, state: dict | None) -> str | None:
    """None when a production edit is allowed."""
    if state is None or state.get("phase") != "red":
        phase = (state or {}).get("phase")
        if phase == "green":
            return (
                "TDD: the suite is green. Add a failing XCTest and run "
                "scripts/tdd-xctest.sh before editing Sources."
            )
        if phase == "partial":
            return (
                "TDD: the filtered run passed. Run scripts/tdd-xctest.sh "
                "with no --filter so the full suite can go green, and add a "
                "new failing test before more production edits."
            )
        return (
            "TDD: no failing XCTest is on record. Change a test under Tests/, "
            "run scripts/tdd-xctest.sh, and wait until it fails because the "
            "behavior is missing. Then edit Sources."
        )
    if not state.get("failing"):
        return "TDD: the last run is marked red but named no failing test. Run scripts/tdd-xctest.sh again."
    if state.get("testTreeHash") != tree_hash(root / "Tests"):
        return (
            "TDD: tests changed since the failing run. Run scripts/tdd-xctest.sh "
            "again before editing Sources."
        )
    if not git_swift(root, "Tests"):
        return (
            "TDD: the failure is not from a test you changed. Edit or add an "
            "XCTest for this behavior, then run scripts/tdd-xctest.sh."
        )
    return None


def classify(root: Path, raw: str, cwd: Path) -> str:
    path = Path(raw)
    if not path.is_absolute():
        path = (cwd / path).resolve()
    else:
        path = path.resolve()
    try:
        rel = path.relative_to(root.resolve())
    except ValueError:
        return "outside"
    text = rel.as_posix()
    if text.startswith("Sources/") and text.endswith(".swift"):
        return "production"
    if text.startswith("Tests/") and text.endswith(".swift"):
        return "test"
    return "other"


def edited_paths(tool_input: object) -> list[str]:
    found: list[str] = []
    if not isinstance(tool_input, dict):
        return found
    for key in ("file_path", "filePath", "path", "target_file", "targetFile"):
        value = tool_input.get(key)
        if isinstance(value, str) and value:
            found.append(value)
    edits = tool_input.get("edits")
    if isinstance(edits, list):
        for edit in edits:
            found.extend(edited_paths(edit))
    return found


def command_writes_sources(command: str, cwd: Path, root: Path) -> bool:
    stripped = FD_TO_FD.sub(" ", command)
    if not FILE_WRITE.search(stripped):
        return False
    if "Sources/" not in stripped and "mpeg-stream-edit/Sources/" not in command:
        return False
    try:
        cwd.resolve().relative_to(root.resolve())
        cwd_in_repo = True
    except ValueError:
        cwd_in_repo = False
    mentions_repo = "mpeg-stream-edit/Sources/" in command or str(root) in command
    if not cwd_in_repo and not mentions_repo:
        return False
    for match in SOURCE_TOKEN.finditer(command):
        if classify(root, match.group(0), cwd) == "production":
            return True
    if cwd_in_repo:
        for match in re.finditer(r"Sources/[^\s'\"|;]+?\.swift", stripped):
            if classify(root, match.group(0), cwd) == "production":
                return True
    return False


def event_name(payload: dict) -> str:
    raw = str(payload.get("hook_event_name") or payload.get("hookEventName") or "")
    return raw.replace("_", "").lower()


def tool_input(payload: dict) -> dict:
    value = payload.get("toolInput")
    if isinstance(value, dict):
        return value
    value = payload.get("tool_input")
    return value if isinstance(value, dict) else {}


def tool_command(payload: dict) -> str:
    value = tool_input(payload).get("command")
    return value if isinstance(value, str) else ""


def flatten_text(value: object, limit: int = 200_000) -> str:
    parts: list[str] = []
    used = 0

    def walk(item: object) -> None:
        nonlocal used
        if used >= limit:
            return
        if isinstance(item, str):
            parts.append(item[: limit - used])
            used += len(item)
        elif isinstance(item, dict):
            for child in item.values():
                walk(child)
        elif isinstance(item, list):
            for child in item:
                walk(child)

    walk(value)
    return "\n".join(parts)


def is_test_command(command: str) -> bool:
    return bool(re.search(r"(^|[/\s])(swift\s+test|tdd-xctest\.sh)\b", command))


def command_is_full_suite(command: str) -> bool:
    return "--filter" not in command and "--skip" not in command


def on_edit(root: Path, payload: dict) -> int:
    cwd = Path(str(payload.get("cwd") or root))
    paths = edited_paths(tool_input(payload))
    command = tool_command(payload)
    production = [path for path in paths if classify(root, path, cwd) == "production"]
    if command and command_writes_sources(command, cwd, root):
        production.append(command)
    if not production:
        return allow()
    reason = red_reason(root, load_state(root))
    if reason:
        target = production[0]
        return deny(f"{reason}\nRefused: {target}")
    return allow()


def on_post(root: Path, payload: dict) -> int:
    command = tool_command(payload)
    if not is_test_command(command):
        return allow()
    if payload.get("toolResultTruncated") or payload.get("tool_result_truncated"):
        text = flatten_text(payload.get("toolResult") or payload.get("tool_response"))
        parsed = parse_xctest(text)
        if parsed is None or parsed["failed"] == 0:
            return emit(
                {
                    "hookSpecificOutput": {
                        "hookEventName": "PostToolUse",
                        "additionalContext": (
                            "TDD: test output was truncated, so it was not recorded "
                            "as green. Run scripts/tdd-xctest.sh."
                        ),
                    }
                },
                0,
            )
    text = flatten_text(payload.get("toolResult") or payload.get("tool_response"))
    state = record(
        root,
        text,
        0 if parse_xctest(text) and parse_xctest(text)["failed"] == 0 else 1,
        command_is_full_suite(command),
    )
    return emit(
        {
            "hookSpecificOutput": {
                "hookEventName": "PostToolUse",
                "additionalContext": (
                    f"TDD phase is {state['phase']}. "
                    f"Failing: {', '.join(state['failing']) or 'none'}."
                ),
            }
        },
        0,
    )


def on_stop(root: Path) -> int:
    dirty = git_swift(root, "Sources")
    if not dirty:
        return allow()
    state = load_state(root)
    if (
        state
        and state.get("phase") == "green"
        and state.get("fullSuite")
        and state.get("testTreeHash") == tree_hash(root / "Tests")
        and state.get("productionTreeHash") == tree_hash(root / "Sources")
    ):
        return allow()
    files = ", ".join(dirty[:8])
    return block(
        "TDD: Sources Swift changed and the full XCTest suite is not green "
        "for this tree. Run scripts/tdd-xctest.sh with no --filter until it "
        f"passes. Dirty: {files}"
    )


def handle(payload: dict) -> int:
    root = repo_root()
    name = event_name(payload)
    if name in ("pretooluse",):
        return on_edit(root, payload)
    if name in ("posttooluse",):
        return on_post(root, payload)
    if name == "stop":
        return on_stop(root)
    return allow()


def cmd_record(argv: list[str]) -> int:
    log_path = ""
    exit_code = 1
    full = False
    args = argv
    while args:
        flag = args.pop(0)
        if flag == "--log" and args:
            log_path = args.pop(0)
        elif flag == "--exit" and args:
            exit_code = int(args.pop(0))
        elif flag == "--full-suite" and args:
            full = args.pop(0) == "1"
        else:
            print(f"unknown argument: {flag}", file=sys.stderr)
            return 2
    if not log_path:
        print("record requires --log", file=sys.stderr)
        return 2
    text = Path(log_path).read_text(errors="replace")
    state = record(repo_root(), text, exit_code, full)
    print(f"tdd-guard: phase {state['phase']}")
    return 0


def self_test() -> int:
    import tempfile

    log_fail = (
        "Test Case '-[PlayerBridgeTests.TransportTests testLeft]' failed (0.001 seconds).\n"
        "Executed 2 tests, with 1 failure (1 unexpected) in 0.1 (0.1) seconds\n"
    )
    log_pass = "Executed 2 tests, with 0 failures (0 unexpected) in 0.1 (0.1) seconds\n"
    log_linux = (
        "Test Case 'Type.method' failed (0.001 seconds).\n"
        "Executed 1 test, with 1 failure (1 unexpected) in 0.1 (0.1) seconds\n"
    )
    log_skipped = (
        "Test Case '-[MediaCoreTests.MediaCoreTests testSnap]' failed (0.01 seconds).\n"
        "Executed 4 tests, with 1 test skipped and 1 failure (1 unexpected) in 0.2 (0.2) seconds\n"
    )
    log_skipped_pass = (
        "Executed 4 tests, with 2 tests skipped and 0 failures (0 unexpected) "
        "in 0.1 (0.1) seconds\n"
    )
    log_multi = (
        "Test Case '-[FirstTests testOne]' failed (0.001 seconds).\n"
        "Executed 2 tests, with 1 failure (1 unexpected) in 0.1 (0.1) seconds\n"
        "Test Case 'Type.method' failed (0.001 seconds).\n"
        "Executed 3 tests, with 1 test skipped and 1 failure (1 unexpected) in 0.1 (0.1) seconds\n"
        "Executed 5 tests, with 1 test skipped and 2 failures (2 unexpected) in 0.2 (0.2) seconds\n"
    )
    parsed = parse_xctest(log_fail)
    assert parsed and parsed["failed"] == 1
    assert parsed["names"] == ["PlayerBridgeTests.TransportTests testLeft"]
    assert parse_xctest(log_pass)["failed"] == 0
    linux = parse_xctest(log_linux)
    assert linux and linux["names"] == ["Type.method"] and linux["failed"] == 1
    skipped = parse_xctest(log_skipped)
    assert skipped and skipped["total"] == 4 and skipped["failed"] == 1
    assert skipped["names"] == ["MediaCoreTests.MediaCoreTests testSnap"]
    skipped_pass = parse_xctest(log_skipped_pass)
    assert skipped_pass and skipped_pass["failed"] == 0 and skipped_pass["total"] == 4
    multi = parse_xctest(log_multi)
    assert multi and multi["total"] == 5 and multi["failed"] == 2
    assert multi["names"] == ["FirstTests testOne", "Type.method"]
    assert parse_xctest("error: compile failed") is None

    tmp = Path(tempfile.mkdtemp(prefix="tdd-guard-"))
    os.environ["TDD_GUARD_ROOT"] = str(tmp)
    (tmp / "Sources").mkdir()
    (tmp / "Tests").mkdir()
    (tmp / "Sources" / "A.swift").write_text("let a = 1\n")
    (tmp / "Tests" / "ATests.swift").write_text("import XCTest\n")
    subprocess.run(["git", "init", "-q"], cwd=tmp, check=True)
    subprocess.run(["git", "config", "user.email", "t@example.com"], cwd=tmp, check=True)
    subprocess.run(["git", "config", "user.name", "t"], cwd=tmp, check=True)
    subprocess.run(["git", "add", "."], cwd=tmp, check=True)
    subprocess.run(["git", "commit", "-qm", "base"], cwd=tmp, check=True)

    denied = handle(
        {
            "hook_event_name": "PreToolUse",
            "cwd": str(tmp),
            "toolInput": {"file_path": "Sources/A.swift"},
        }
    )
    assert denied == 2, denied

    allowed_test = handle(
        {
            "hook_event_name": "PreToolUse",
            "cwd": str(tmp),
            "toolInput": {"file_path": "Tests/ATests.swift"},
        }
    )
    assert allowed_test == 0

    (tmp / "Tests" / "ATests.swift").write_text("import XCTest\nfunc testLeft() {}\n")
    record(tmp, log_fail, 1, True)
    assert red_reason(tmp, load_state(tmp)) is None
    assert (
        handle(
            {
                "hook_event_name": "PreToolUse",
                "cwd": str(tmp),
                "toolInput": {"file_path": str(tmp / "Sources" / "A.swift")},
            }
        )
        == 0
    )

    shell_denied = handle(
        {
            "hook_event_name": "PreToolUse",
            "cwd": str(tmp),
            "toolName": "run_terminal_command",
            "toolInput": {"command": "echo x > Sources/A.swift"},
        }
    )
    # Still red, so a write is allowed. Flip to green and try again.
    assert shell_denied == 0
    (tmp / "Sources" / "A.swift").write_text("let a = 2\n")
    record(tmp, log_pass, 0, True)
    assert (
        handle(
            {
                "hook_event_name": "PreToolUse",
                "cwd": str(tmp),
                "toolInput": {"command": "echo x > Sources/A.swift"},
            }
        )
        == 2
    )
    assert handle({"hook_event_name": "Stop", "cwd": str(tmp)}) == 0

    (tmp / "Sources" / "A.swift").write_text("let a = 3\n")
    assert handle({"hook_event_name": "Stop", "cwd": str(tmp)}) == 2

    outside = handle(
        {
            "hook_event_name": "PreToolUse",
            "cwd": "/",
            "toolInput": {"file_path": "/tmp/not-the-repo/Sources/A.swift"},
        }
    )
    assert outside == 0

    def make_repo(prefix: str) -> Path:
        repo = Path(tempfile.mkdtemp(prefix=prefix))
        (repo / "Sources").mkdir()
        (repo / "Tests").mkdir()
        (repo / "Sources" / "A.swift").write_text("let a = 1\n")
        (repo / "Tests" / "ATests.swift").write_text("import XCTest\n")
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        subprocess.run(["git", "config", "user.email", "t@example.com"], cwd=repo, check=True)
        subprocess.run(["git", "config", "user.name", "t"], cwd=repo, check=True)
        subprocess.run(["git", "add", "."], cwd=repo, check=True)
        subprocess.run(["git", "commit", "-qm", "base"], cwd=repo, check=True)
        return repo

    compile_log = "Tests/ATests.swift:2:5: error: cannot find 'Missing' in scope\n"
    sources_log = "Sources/A.swift:1:1: error: cannot find 'Missing' in scope\n"

    dirty = make_repo("tdd-guard-compile-")
    (dirty / "Tests" / "ATests.swift").write_text("import XCTest\nlet x: Missing\n")
    state = record(dirty, compile_log, 1, True)
    assert state["phase"] == "red", state
    assert state["failing"] == ["Tests/ATests.swift:2:5"]

    untracked = make_repo("tdd-guard-untracked-")
    (untracked / "Tests" / "NewTests.swift").write_text("import XCTest\nlet x: Missing\n")
    state = record(
        untracked,
        "Tests/NewTests.swift:2:1: error: cannot find 'Missing' in scope\n",
        1,
        True,
    )
    assert state["phase"] == "red", state
    assert state["failing"] == ["Tests/NewTests.swift:2:1"]

    staged = make_repo("tdd-guard-staged-")
    (staged / "Tests" / "ATests.swift").write_text("import XCTest\nlet x: Missing\n")
    subprocess.run(["git", "add", "Tests/ATests.swift"], cwd=staged, check=True)
    state = record(staged, compile_log, 1, True)
    assert state["phase"] == "red", state
    assert state["failing"] == ["Tests/ATests.swift:2:5"]

    sources_only = make_repo("tdd-guard-sources-")
    (sources_only / "Tests" / "ATests.swift").write_text(
        "import XCTest\n// dirty, but the diagnostic is only in Sources\n"
    )
    state = record(sources_only, sources_log, 1, True)
    assert state["phase"] == "none", state
    assert state["failing"] == []

    unchanged = make_repo("tdd-guard-clean-")
    state = record(unchanged, compile_log, 1, True)
    assert state["phase"] == "none", state
    assert state["failing"] == []

    zero_exit = make_repo("tdd-guard-zero-")
    (zero_exit / "Tests" / "ATests.swift").write_text("import XCTest\nlet x: Missing\n")
    state = record(zero_exit, compile_log, 0, True)
    assert state["phase"] == "none", state
    assert state["failing"] == []

    # Swift Testing Red
    st_fail = "✘ Test PlayerBridgeTests/example()\nTest run with 1 test in 0.1 seconds\n"
    state = record(make_repo("tdd-st-red-"), st_fail, 1, True)
    assert state["phase"] == "red", state
    assert "PlayerBridgeTests/example()" in state["failing"]

    # Swift Testing Green (full)
    st_pass = "Test run with 2 tests in 0.1 seconds\n"
    state = record(make_repo("tdd-st-green-"), st_pass, 0, True)
    assert state["phase"] == "green", state
    assert state.get("executed") == 2

    # Mixed: XCTest pass + Swift Testing fail stays Red
    mixed = (
        "Executed 3 tests, with 0 failures (0 unexpected) in 0.1 seconds\n"
        "✘ Test MediaCoreTests/characterization()\n"
        "Test run with 1 test in 0.05 seconds\n"
    )
    state = record(make_repo("tdd-mixed-"), mixed, 1, True)
    assert state["phase"] == "red", state
    assert any("characterization" in n for n in state["failing"])

    # 0 executed rejected
    zero = "Executed 0 tests, with 0 failures\n"
    state = record(make_repo("tdd-zero-exec-"), zero, 0, True)
    assert state["phase"] == "none", state
    assert "0 executed" in (state.get("note") or "")

    # Package.swift compile does not advance
    pkg_log = "Package.swift:1:1: error: cannot find 'Missing'\n"
    state = record(make_repo("tdd-pkg-"), pkg_log, 1, True)
    assert state["phase"] == "none", state
    assert "not advanced" in (state.get("note") or "")

    print("tdd-guard self-test passed")
    return 0


def main(argv: list[str]) -> int:
    if len(argv) > 1 and argv[1] == "record":
        return cmd_record(argv[2:])
    if len(argv) > 1 and argv[1] == "self-test":
        return self_test()
    if len(argv) > 1 and argv[1] not in ("hook",):
        print("usage: tdd_guard.py [hook|record|self-test]", file=sys.stderr)
        return 2
    raw = sys.stdin.read()
    if not raw.strip():
        return allow()
    try:
        payload = json.loads(raw)
    except json.JSONDecodeError:
        return deny("TDD hook received malformed event JSON.")
    if not isinstance(payload, dict):
        return deny("TDD hook expected a JSON object.")
    return handle(payload)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
