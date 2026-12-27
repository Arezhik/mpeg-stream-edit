#!/usr/bin/env bash
# Run at the end of issue/PR closeout.
# Exits 0 (0 tokens) if no failures and no anti-patterns were logged.
# Otherwise summarizes telemetry and invokes grok retrospective.

set -euo pipefail

TELEMETRY_LOG="${TDD_TELEMETRY_LOG:-/tmp/tdd-session-telemetry.jsonl}"
SKILL=".grok/skills/tdd-retrospective.md"

if [[ ! -f "$TELEMETRY_LOG" ]]; then
  echo "No telemetry log found. Nothing to retrospect."
  exit 0
fi

# Count failures and anti-patterns
FAILURES=$(grep -c '"type": "failure"' "$TELEMETRY_LOG" 2>/dev/null || true)
FULL_SUITE=$(grep -c '"type": "full_suite"' "$TELEMETRY_LOG" 2>/dev/null || true)
REPEATED_READS=$(grep '"type": "read"' "$TELEMETRY_LOG" 2>/dev/null | \
  jq -r '.path' 2>/dev/null | sort | uniq -c | awk '$1 >= 3 {c++} END {print c+0}' || echo 0)

ANTI_PATTERNS=$((FULL_SUITE + REPEATED_READS))

if [[ "$FAILURES" -eq 0 && "$ANTI_PATTERNS" -eq 0 ]]; then
  echo "Clean session: 0 failures, 0 anti-patterns. Skipping retrospective (0 tokens)."
  rm -f "$TELEMETRY_LOG"
  exit 0
fi

echo "=== TDD Session Telemetry Summary ==="
echo "Failures: $FAILURES"
echo "Full-suite runs (no filter): $FULL_SUITE"
echo "Files read 3+ times: $REPEATED_READS"
echo ""
echo "--- Recent events ---"
tail -n 20 "$TELEMETRY_LOG" | jq -c '.' 2>/dev/null || tail -n 20 "$TELEMETRY_LOG"
echo ""

if [[ ! -f "$SKILL" ]]; then
  echo "Warning: skill file $SKILL not found. Skipping grok invocation."
  rm -f "$TELEMETRY_LOG"
  exit 0
fi

echo "Invoking retrospective skill..."
# Invoke grok with the skill; limit turns
if command -v grok >/dev/null 2>&1; then
  grok --max-turns 6 "$(cat "$SKILL")" || true
else
  echo "grok CLI not available; retrospective skill content:"
  cat "$SKILL"
fi

# Always clean up log after retro
rm -f "$TELEMETRY_LOG"
echo "Telemetry log cleaned up."
exit 0
