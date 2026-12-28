#!/usr/bin/env bash
# Run one targeted xcodebuild test from a dedicated git worktree on the local Apple Silicon Mac.
# Does not touch the primary checkout. Exits immediately on Linux.
set -uo pipefail

usage() {
  cat <<EOF
Usage: scripts/verify-macos-worktree.sh <only-testing> [branch-or-sha]

  <only-testing>   Value for -only-testing: (e.g. MPEGStreamEditUITests/SmokeTest)
  [branch-or-sha]  Optional ref to check out in the worktree (default: current HEAD)

Environment:
  MF_WORKTREE      Default: ../mpeg-stream-edit-agent-worktree
  MF_DERIVED_DATA  Default: /tmp/mse-agent-derived-data

Requires: Xcode 27.1 (xcode-select), XcodeGen, Homebrew ffmpeg.
Exits 1 on Linux before creating a worktree. See docs/macos-worktree-runner.md.
EOF
}

if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
  usage
  exit 0
fi

if [[ $# -lt 1 ]]; then
  usage
  exit 2
fi

ONLY_TESTING="$1"
REF="${2:-HEAD}"

if [[ "$(uname -s)" == "Linux" ]]; then
  echo "verify-macos-worktree.sh: Linux is not supported. Use GitHub-hosted macOS CI." >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORKTREE="${MF_WORKTREE:-$(cd "$ROOT/.." && pwd)/mpeg-stream-edit-agent-worktree}"
DERIVED="${MF_DERIVED_DATA:-/tmp/mse-agent-derived-data}"

if [[ -d "$WORKTREE" ]]; then
  if ! git -C "$WORKTREE" diff --quiet || ! git -C "$WORKTREE" diff --cached --quiet; then
    echo "Worktree $WORKTREE is dirty. Aborting." >&2
    exit 1
  fi
fi

git -C "$ROOT" fetch --quiet || true
if [[ ! -d "$WORKTREE" ]]; then
  git -C "$ROOT" worktree add --detach "$WORKTREE" "$REF" || exit 1
else
  git -C "$WORKTREE" checkout --detach "$REF" || exit 1
fi

cd "$WORKTREE/App"
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate
else
  echo "xcodegen not found. Install with: brew install xcodegen" >&2
  exit 1
fi

xcodebuild test \
  -project MPEGStreamEdit.xcodeproj \
  -scheme MPEGStreamEdit \
  -destination 'platform=macOS' \
  -derivedDataPath "$DERIVED" \
  -only-testing:"$ONLY_TESTING" \
  2>&1 | tee /tmp/mse-xcodebuild.log

grep -E 'error:|failed|TEST SUCCEEDED|TEST FAILED' /tmp/mse-xcodebuild.log || true
