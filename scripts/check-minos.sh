#!/bin/bash
# Read LC_BUILD_VERSION / LC_VERSION_MIN_MACOSX and reject binaries that are too new
# or still linked to Homebrew.
#
#   scripts/check-minos.sh --self-test
#   scripts/check-minos.sh --parse < load-command.txt
#   scripts/check-minos.sh --max 14.0 App.app/Contents/MacOS/MPEGStreamEdit ...
set -euo pipefail

usage() {
  echo "Usage: scripts/check-minos.sh --self-test | --parse | --max <minos> <file>..." >&2
  exit 2
}

parse_minos() {
  awk '
    $1 == "cmd" && $2 == "LC_BUILD_VERSION" { mode = "build"; next }
    $1 == "cmd" && $2 == "LC_VERSION_MIN_MACOSX" { mode = "legacy"; next }
    $1 == "cmd" { mode = "" }
    mode == "build" && $1 == "minos" { print $2; found = 1; exit }
    mode == "legacy" && $1 == "version" { print $2; found = 1; exit }
    END { if (!found) exit 1 }
  '
}

version_gt() {
  local top
  top=$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)
  [[ "$top" == "$1" && "$1" != "$2" ]]
}

load_commands() {
  local file="$1"
  if command -v vtool >/dev/null 2>&1; then
    vtool -show-build "$file"
    return
  fi
  if command -v otool >/dev/null 2>&1; then
    otool -l "$file"
    return
  fi
  echo "error: need vtool or otool to read $file" >&2
  return 1
}

linked_outside_system() {
  local file="$1"
  if ! command -v otool >/dev/null 2>&1; then
    echo "error: need otool -L to check $file" >&2
    return 1
  fi
  otool -L "$file" | awk '/\(compatibility version/ { print $1 }' | grep -E '/opt/homebrew/|/usr/local/' || true
}

check_file() {
  local max="$1"
  local file="$2"
  local minos bad
  [[ -f "$file" ]] || { echo "error: not a file: $file" >&2; return 1; }
  minos=$(load_commands "$file" | parse_minos) || {
    echo "error: no macOS minimum version in $file" >&2
    return 1
  }
  if version_gt "$minos" "$max"; then
    echo "error: $file requires macOS $minos, newer than $max" >&2
    return 1
  fi
  bad=$(linked_outside_system "$file") || return 1
  if [[ -n "$bad" ]]; then
    echo "error: $file still references /opt/homebrew or /usr/local:" >&2
    printf '%s\n' "$bad" >&2
    return 1
  fi
}

self_test() {
  local got
  got=$(parse_minos <<'EOF'
cmd LC_BUILD_VERSION
platform MACOS
minos 26.0
sdk 26.1
EOF
)
  [[ "$got" == "26.0" ]] || { echo "parse build minos failed: $got" >&2; return 1; }
  got=$(parse_minos <<'EOF'
cmd LC_VERSION_MIN_MACOSX
version 14.0
sdk 14.5
EOF
)
  [[ "$got" == "14.0" ]] || { echo "parse legacy version failed: $got" >&2; return 1; }
  version_gt 26.0 14.0 || { echo "26.0 should be greater than 14.0" >&2; return 1; }
  version_gt 15.0 15.0 && { echo "equal versions must not count as greater" >&2; return 1; }
  version_gt 14.0 15.0 && { echo "14.0 must not be greater than 15.0" >&2; return 1; }
  echo "check-minos self-test passed"
}

if [[ $# -lt 1 ]]; then
  usage
fi

case "$1" in
  --self-test)
    self_test
    ;;
  --parse)
    parse_minos
    ;;
  --max)
    [[ $# -ge 3 ]] || usage
    max="$2"
    shift 2
    status=0
    for file in "$@"; do
      check_file "$max" "$file" || status=1
    done
    exit "$status"
    ;;
  *)
    usage
    ;;
esac
