#!/usr/bin/env python3
"""
TDD session telemetry hook.
Logs tool events and injects circuit-breaker nudges via additionalContext.
"""
import json
import os
import sys
from collections import defaultdict
from datetime import datetime, timezone

TELEMETRY_LOG = os.environ.get("TDD_TELEMETRY_LOG", "/tmp/tdd-session-telemetry.jsonl")

# Anti-pattern counters (in-memory per process; persisted via log for retro)
SESSION = {
    "failures": [],
    "reads": defaultdict(int),
    "full_suite_runs": 0,
}

def load_session_state():
    """Rehydrate counters from recent log lines (best-effort, last N events)."""
    if not os.path.exists(TELEMETRY_LOG):
        return
    try:
        with open(TELEMETRY_LOG, "r") as f:
            lines = f.readlines()[-200:]  # recent window
        for line in lines:
            try:
                evt = json.loads(line)
                if evt.get("type") == "failure":
                    SESSION["failures"].append(evt.get("cmd", ""))
                elif evt.get("type") == "read":
                    SESSION["reads"][evt.get("path", "")] += 1
                elif evt.get("type") == "full_suite":
                    SESSION["full_suite_runs"] += 1
            except Exception:
                pass
    except Exception:
        pass

def append_event(event: dict):
    event["ts"] = datetime.now(timezone.utc).isoformat()
    try:
        os.makedirs(os.path.dirname(TELEMETRY_LOG), exist_ok=True)
        with open(TELEMETRY_LOG, "a") as f:
            f.write(json.dumps(event) + "\n")
    except Exception:
        pass

def is_test_or_build_cmd(cmd: str) -> bool:
    if not cmd:
        return False
    cmd_l = cmd.lower()
    return any(x in cmd_l for x in (
        "swift test", "xcodebuild", "pytest", "ctest",
        "tdd-xctest.sh", "swift build"
    ))

def is_failure(exit_code) -> bool:
    try:
        return int(exit_code) != 0
    except (TypeError, ValueError):
        return False

def has_filter(cmd: str) -> bool:
    if not cmd:
        return False
    # Common filter flags across test runners
    return any(flag in cmd for flag in (
        "--filter", "-only-testing", "--only-testing",
        "--filter-test"
    )) or ("tdd-xctest.sh" in cmd and "--filter" in cmd)

def emit_nudge(message: str):
    """Output additionalContext for the agent."""
    payload = {
        "additionalContext": message
    }
    print(json.dumps(payload))

def main():
    load_session_state()

    # Hook receives tool use JSON on stdin
    try:
        raw = sys.stdin.read()
        if not raw.strip():
            return
        data = json.loads(raw)
    except Exception:
        return

    tool = data.get("tool", "")
    args = data.get("args") or {}
    result = data.get("result") or {}

    # --- Bash / shell commands ---
    if tool in ("Bash", "bash"):
        cmd = args.get("command") or args.get("cmd") or ""
        exit_code = result.get("exit_code") or result.get("exitCode") or result.get("code")

        if is_test_or_build_cmd(cmd):
            if is_failure(exit_code):
                SESSION["failures"].append(cmd)
                append_event({"type": "failure", "cmd": cmd, "exit": exit_code})
                # 3 consecutive failures
                recent = SESSION["failures"][-3:]
                if len(recent) >= 3 and all(is_test_or_build_cmd(c) for c in recent):
                    emit_nudge(
                        "Circuit breaker: 3 consecutive test/build failures detected. "
                        "Stop and diagnose the root cause before retrying. "
                        "Consider running a single failing test with --filter."
                    )
            else:
                # success resets consecutive counter for this session window
                if SESSION["failures"]:
                    SESSION["failures"].clear()

            # Full suite without filter
            if not has_filter(cmd):
                SESSION["full_suite_runs"] += 1
                append_event({"type": "full_suite", "cmd": cmd})
                if SESSION["full_suite_runs"] >= 1:
                    emit_nudge(
                        "Anti-pattern: full test suite run without --filter. "
                        "Prefer targeted tests during TDD to keep feedback loops fast."
                    )

        append_event({"type": "bash", "cmd": cmd[:200], "exit": exit_code})

    # --- File reads ---
    elif tool in ("Read", "View", "read", "view"):
        path = args.get("file_path") or args.get("path") or args.get("file") or ""
        if path:
            SESSION["reads"][path] += 1
            append_event({"type": "read", "path": path})
            if SESSION["reads"][path] >= 3:
                emit_nudge(
                    f"Circuit breaker: file '{path}' has been read 3+ times this session. "
                    "Consider summarizing or extracting the relevant section instead of re-reading."
                )

    # --- Edits (just log) ---
    elif tool in ("Edit", "Write", "MultiEdit", "edit", "write"):
        path = args.get("file_path") or args.get("path") or ""
        append_event({"type": "edit", "path": path, "tool": tool})

if __name__ == "__main__":
    main()
