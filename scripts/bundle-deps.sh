#!/bin/bash
# Copy libmpv, ffmpeg, and ffprobe into MPEGStreamEdit.app and rewrite install names.
# Usage: scripts/bundle-deps.sh <path-to-MPEGStreamEdit.app> [--sign-identity <id>]
set -euo pipefail

usage() {
  echo "Usage: scripts/bundle-deps.sh <path-to-MPEGStreamEdit.app> [--sign-identity <id>]" >&2
  exit 2
}

APP=""
SIGN_IDENTITY=""
SIGN_EXPLICIT=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign-identity)
      [[ $# -ge 2 ]] || usage
      SIGN_IDENTITY="$2"
      SIGN_EXPLICIT=1
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    --)
      shift
      break
      ;;
    -*)
      echo "error: unknown option: $1" >&2
      usage
      ;;
    *)
      if [[ -n "$APP" ]]; then
        echo "error: unexpected argument: $1" >&2
        usage
      fi
      APP="$1"
      shift
      ;;
  esac
done

if [[ $# -gt 0 ]]; then
  echo "error: unexpected argument: $1" >&2
  usage
fi

[[ -n "$APP" ]] || usage

if [[ "$SIGN_EXPLICIT" -eq 0 ]]; then
  if [[ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]]; then
    SIGN_IDENTITY="$EXPANDED_CODE_SIGN_IDENTITY"
  else
    SIGN_IDENTITY="-"
  fi
fi

if [[ ! -d "$APP" ]]; then
  echo "error: app bundle is not a directory: $APP" >&2
  exit 1
fi
if [[ ! -d "$APP/Contents" ]]; then
  echo "error: $APP does not look like an application bundle (missing Contents/)" >&2
  exit 1
fi

LIBMPV_PATH="${LIBMPV_PATH:-/opt/homebrew/lib/libmpv.2.dylib}"
FFMPEG_PATH="${FFMPEG_PATH:-/opt/homebrew/bin/ffmpeg}"
FFPROBE_PATH="${FFPROBE_PATH:-/opt/homebrew/bin/ffprobe}"

if [[ ! -e "$LIBMPV_PATH" ]]; then
  echo "error: libmpv not found at $LIBMPV_PATH (set LIBMPV_PATH to override)" >&2
  exit 1
fi
if [[ ! -e "$FFMPEG_PATH" ]]; then
  echo "error: ffmpeg not found at $FFMPEG_PATH (set FFMPEG_PATH to override)" >&2
  exit 1
fi
if [[ ! -e "$FFPROBE_PATH" ]]; then
  echo "error: ffprobe not found at $FFPROBE_PATH (set FFPROBE_PATH to override)" >&2
  exit 1
fi

FRAMEWORKS="$APP/Contents/Frameworks"
BIN_DIR="$APP/Contents/Resources/bin"
MAIN_BIN="$APP/Contents/MacOS/MPEGStreamEdit"
mkdir -p "$FRAMEWORKS" "$BIN_DIR"

STAMP=$(mktemp -d)
trap 'rm -rf "$STAMP"' EXIT

QUEUE=()
ORIGIN_DEST=()
ORIGIN_SRC=()

remember() {
  ORIGIN_DEST+=("$1")
  ORIGIN_SRC+=("$2")
}

origin_for() {
  local want="$1"
  local i
  for i in "${!ORIGIN_DEST[@]}"; do
    if [[ "${ORIGIN_DEST[$i]}" == "$want" ]]; then
      printf '%s\n' "${ORIGIN_SRC[$i]}"
      return 0
    fi
  done
  echo "error: no source recorded for $want" >&2
  return 1
}

real_path() {
  local path="$1"
  local dir link guard
  guard=0
  while [[ -L "$path" ]]; do
    guard=$((guard + 1))
    if [[ "$guard" -gt 40 ]]; then
      echo "error: symlink loop at $1" >&2
      return 1
    fi
    dir=$(dirname "$path")
    link=$(readlink "$path") || return 1
    if [[ "$link" != /* ]]; then
      path="$dir/$link"
    else
      path="$link"
    fi
  done
  if [[ ! -e "$path" ]]; then
    echo "error: path does not exist: $path" >&2
    return 1
  fi
  dir=$(cd "$(dirname "$path")" && pwd -P) || return 1
  printf '%s\n' "$dir/$(basename "$path")"
}

is_system_dep() {
  case "$1" in
    /System/Library/*|/usr/lib/*) return 0 ;;
    *) return 1 ;;
  esac
}

list_deps() {
  local file="$1"
  otool -L "$file" | awk '/\(compatibility version/ { print $1 }'
}

list_rpaths() {
  local file="$1"
  otool -l "$file" | awk '
    $1 == "cmd" && $2 == "LC_RPATH" { want = 1; next }
    want && $1 == "path" { print $2; want = 0 }
  '
}

install_copy() {
  local src_real="$1"
  local dest="$2"
  if [[ -e "$dest" ]]; then
    chmod u+w "$dest" || true
  fi
  cp -f "$src_real" "$dest"
  chmod u+w "$dest"
  chmod a+x "$dest"
}

resolve_dep() {
  local ref="$1"
  local origin="$2"
  local origin_dir base candidate rpath expanded rpaths
  origin_dir=$(dirname "$origin")

  case "$ref" in
    @rpath/*)
      base="${ref#@rpath/}"
      rpaths=$(list_rpaths "$origin") || return 1
      while IFS= read -r rpath; do
        [[ -n "$rpath" ]] || continue
        expanded="$rpath"
        expanded="${expanded/@loader_path/$origin_dir}"
        expanded="${expanded/@executable_path/$origin_dir}"
        candidate="$expanded/$base"
        if [[ -e "$candidate" ]]; then
          real_path "$candidate"
          return 0
        fi
      done <<< "$rpaths"
      ;;
    @loader_path/*)
      base="${ref#@loader_path/}"
      candidate="$origin_dir/$base"
      if [[ -e "$candidate" ]]; then
        real_path "$candidate"
        return 0
      fi
      ;;
    @executable_path/*)
      base="${ref#@executable_path/}"
      candidate="$origin_dir/$base"
      if [[ -e "$candidate" ]]; then
        real_path "$candidate"
        return 0
      fi
      ;;
    /*)
      if [[ -e "$ref" ]]; then
        real_path "$ref"
        return 0
      fi
      echo "error: missing dependency $ref referenced by $origin" >&2
      return 1
      ;;
    *)
      candidate="$origin_dir/$ref"
      if [[ -e "$candidate" ]]; then
        real_path "$candidate"
        return 0
      fi
      ;;
  esac

  base=$(basename "$ref")
  if [[ -n "${DEPS_PREFIX:-}" && -e "$DEPS_PREFIX/lib/$base" ]]; then
    real_path "$DEPS_PREFIX/lib/$base"
    return 0
  fi
  if [[ -e "$origin_dir/$base" ]]; then
    real_path "$origin_dir/$base"
    return 0
  fi
  if [[ "${ALLOW_HOST_BREW:-1}" != "0" && -e "/opt/homebrew/lib/$base" ]]; then
    real_path "/opt/homebrew/lib/$base"
    return 0
  fi
  if [[ "${ALLOW_HOST_BREW:-1}" != "0" && -e "/usr/local/lib/$base" ]]; then
    real_path "/usr/local/lib/$base"
    return 0
  fi
  echo "error: could not resolve $ref referenced by $origin" >&2
  return 1
}

collect_deps() {
  local file="$1"
  local origin="$2"
  local dep resolved base dest previous deps
  deps=$(list_deps "$file") || exit 1
  while IFS= read -r dep; do
    [[ -n "$dep" ]] || continue
    if is_system_dep "$dep"; then
      continue
    fi
    resolved=$(resolve_dep "$dep" "$origin") || exit 1
    if [[ "$resolved" == "$origin" ]]; then
      continue
    fi
    if is_system_dep "$resolved"; then
      continue
    fi
    base=$(basename "$dep")
    if [[ -z "$base" || "$base" == "." || "$base" == ".." ]]; then
      echo "error: refusing dependency name '$base' from $dep" >&2
      exit 1
    fi
    if [[ -f "$STAMP/$base" ]]; then
      previous=$(cat "$STAMP/$base") || exit 1
      if [[ "$previous" != "$resolved" ]]; then
        echo "error: $base already bundled from $previous, also required as $resolved" >&2
        exit 1
      fi
      continue
    fi
    dest="$FRAMEWORKS/$base"
    install_copy "$resolved" "$dest"
    printf '%s\n' "$resolved" > "$STAMP/$base"
    remember "$dest" "$resolved"
    QUEUE+=("$dest")
  done <<< "$deps"
}

rewrite_deps() {
  local file="$1"
  local mode="$2"
  local name dep base new deps
  name=$(basename "$file")
  chmod u+w "$file"
  # Do not codesign --remove-signature first. That can pack __LINKEDIT so
  # install_name_tool rejects the file. Sign again after the rewrite.
  if [[ "$mode" == "dylib" ]]; then
    install_name_tool -id "@rpath/$name" "$file"
  fi
  deps=$(list_deps "$file") || exit 1
  while IFS= read -r dep; do
    [[ -n "$dep" ]] || continue
    if is_system_dep "$dep"; then
      continue
    fi
    if [[ "$mode" == "dylib" && "$dep" == "@rpath/$name" ]]; then
      continue
    fi
    base=$(basename "$dep")
    if [[ "$mode" == "dylib" ]]; then
      new="@loader_path/$base"
    else
      new="@executable_path/../../Frameworks/$base"
    fi
    if [[ "$dep" == "$new" ]]; then
      continue
    fi
    install_name_tool -change "$dep" "$new" "$file"
  done <<< "$deps"
}

sign_item() {
  local target="$1"
  chmod u+w "$target" || true
  if [[ "$SIGN_IDENTITY" == "-" ]]; then
    codesign --force --sign - "$target"
  else
    codesign --force --sign "$SIGN_IDENTITY" --options runtime "$target"
  fi
}

verify_no_brew() {
  local file="$1"
  local deps bad
  deps=$(list_deps "$file") || exit 1
  bad=$(printf '%s\n' "$deps" | grep -E '/opt/homebrew/|/usr/local/' || true)
  if [[ -n "$bad" ]]; then
    echo "error: $file still references /opt/homebrew or /usr/local:" >&2
    printf '%s\n' "$bad" >&2
    exit 1
  fi
}

verify_rpath_present() {
  local file="$1"
  local dep base deps
  deps=$(list_deps "$file") || exit 1
  while IFS= read -r dep; do
    [[ -n "$dep" ]] || continue
    case "$dep" in
      @rpath/*)
        base=$(basename "$dep")
        if [[ ! -f "$FRAMEWORKS/$base" ]]; then
          echo "error: $file depends on @rpath/$base, which is missing from Contents/Frameworks" >&2
          exit 1
        fi
        ;;
    esac
  done <<< "$deps"
}

libmpv_real=$(real_path "$LIBMPV_PATH") || exit 1
ffmpeg_real=$(real_path "$FFMPEG_PATH") || exit 1
ffprobe_real=$(real_path "$FFPROBE_PATH") || exit 1

install_copy "$libmpv_real" "$FRAMEWORKS/libmpv.2.dylib"
install_copy "$ffmpeg_real" "$BIN_DIR/ffmpeg"
install_copy "$ffprobe_real" "$BIN_DIR/ffprobe"

printf '%s\n' "$libmpv_real" > "$STAMP/libmpv.2.dylib"
remember "$FRAMEWORKS/libmpv.2.dylib" "$libmpv_real"
remember "$BIN_DIR/ffmpeg" "$ffmpeg_real"
remember "$BIN_DIR/ffprobe" "$ffprobe_real"

QUEUE=("$FRAMEWORKS/libmpv.2.dylib" "$BIN_DIR/ffmpeg" "$BIN_DIR/ffprobe")
idx=0
while [[ "$idx" -lt "${#QUEUE[@]}" ]]; do
  file="${QUEUE[$idx]}"
  idx=$((idx + 1))
  origin=$(origin_for "$file") || exit 1
  collect_deps "$file" "$origin"
done

shopt -s nullglob
dylibs=("$FRAMEWORKS"/*.dylib)
for dylib in "${dylibs[@]}"; do
  rewrite_deps "$dylib" "dylib"
done
rewrite_deps "$BIN_DIR/ffmpeg" "tool"
rewrite_deps "$BIN_DIR/ffprobe" "tool"

for dylib in "${dylibs[@]}"; do
  sign_item "$dylib"
done
sign_item "$BIN_DIR/ffmpeg"
sign_item "$BIN_DIR/ffprobe"
sign_item "$APP"

if [[ ! -f "$MAIN_BIN" ]]; then
  echo "error: application executable not found at $MAIN_BIN" >&2
  exit 1
fi

verify_no_brew "$MAIN_BIN"
verify_no_brew "$BIN_DIR/ffmpeg"
verify_no_brew "$BIN_DIR/ffprobe"
verify_rpath_present "$BIN_DIR/ffmpeg"
verify_rpath_present "$BIN_DIR/ffprobe"
for dylib in "${dylibs[@]}"; do
  verify_no_brew "$dylib"
  verify_rpath_present "$dylib"
done

echo "Bundled libmpv, ffmpeg, and ffprobe into $APP"
