#!/bin/bash
# Build MPEGStreamEdit, bundle libmpv/ffmpeg/ffprobe, and zip the .app.
# On a newer Mac than the deployment target, pass --deps-prefix with bottles
# built for that target (arm64_sonoma for 14, arm64_sequoia for 15). Host
# Homebrew on macOS 26 is minos 26 and must not be copied into the app.
#
# Usage:
#   scripts/package-app.sh [--configuration Debug|Release]
#                          [--sign-identity <id>]
#                          [--min-macos 14.0]
#                          [--ls-minimum-system-version <ver>]
#                          [--xcode-setting KEY=VALUE]
#                          [--deps-prefix <dir>]
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
Usage: scripts/package-app.sh [--configuration Debug|Release] [--sign-identity <id>] [--min-macos 14.0] [--ls-minimum-system-version <ver>] [--xcode-setting KEY=VALUE] [--deps-prefix <dir>]

--min-macos     Highest macOS this zip may require. Default 14.0.
--ls-minimum-system-version
                Write this value to Info.plist LSMinimumSystemVersion before
                the bundle is signed. Default: leave the built plist unchanged.
--xcode-setting KEY=VALUE
                Extra xcodebuild setting. Repeat for more than one.
                Default: none, so a local build keeps the project settings.
--deps-prefix   Directory with lib/libmpv.2.dylib and bin/ffmpeg, bin/ffprobe.
                Required when the machine's Homebrew binaries need a newer OS
                than --min-macos. Do not point this at /opt/homebrew on macOS 26.
EOF
  exit 2
}

CONFIG="Release"
SIGN_IDENTITY="-"
MIN_MACOS="14.0"
LS_MINIMUM_SYSTEM_VERSION=""
XCODE_SETTINGS=()
DEPS_PREFIX=""
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration)
      [[ $# -ge 2 ]] || usage
      CONFIG="$2"
      shift 2
      ;;
    --sign-identity)
      [[ $# -ge 2 ]] || usage
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --min-macos)
      [[ $# -ge 2 ]] || usage
      MIN_MACOS="$2"
      shift 2
      ;;
    --ls-minimum-system-version)
      [[ $# -ge 2 ]] || usage
      # Positive match: bash 3.2 on macOS rejects "! =~" in [[ ]].
      if [[ "$2" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
        LS_MINIMUM_SYSTEM_VERSION="$2"
      else
        echo "error: --ls-minimum-system-version must look like 15.0" >&2
        exit 2
      fi
      shift 2
      ;;
    --xcode-setting)
      [[ $# -ge 2 ]] || usage
      if [[ "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*=[A-Za-z0-9._-]*$ ]]; then
        XCODE_SETTINGS+=("$2")
      else
        echo "error: --xcode-setting must look like ARCHS=arm64" >&2
        exit 2
      fi
      shift 2
      ;;
    --deps-prefix)
      [[ $# -ge 2 ]] || usage
      DEPS_PREFIX="$2"
      shift 2
      ;;
    -h|--help)
      usage
      ;;
    *)
      echo "error: unexpected argument: $1" >&2
      usage
      ;;
  esac
done

case "$CONFIG" in
  Debug|Release) ;;
  *)
    echo "error: --configuration must be Debug or Release" >&2
    exit 2
    ;;
esac

# bundle-deps.sh runs once below. Leave the Xcode phase idle so it does not sign twice.
unset BUNDLE_DEPS

cd "$ROOT/App"
xcodegen generate

DERIVED="$ROOT/build/DerivedData"
build_cmd=(
  xcodebuild
  -project "$ROOT/App/MPEGStreamEdit.xcodeproj"
  -scheme MPEGStreamEdit
  -destination 'platform=macOS'
  -configuration "$CONFIG"
  -derivedDataPath "$DERIVED"
  build
)
settings_cmd=(
  xcodebuild
  -project "$ROOT/App/MPEGStreamEdit.xcodeproj"
  -scheme MPEGStreamEdit
  -destination 'platform=macOS'
  -configuration "$CONFIG"
  -derivedDataPath "$DERIVED"
  -showBuildSettings
)
if [[ ${#XCODE_SETTINGS[@]} -gt 0 ]]; then
  build_cmd+=("${XCODE_SETTINGS[@]}")
  settings_cmd+=("${XCODE_SETTINGS[@]}")
fi
"${build_cmd[@]}"

settings=$("${settings_cmd[@]}") || exit 1

parsed=$(
  printf '%s\n' "$settings" | awk -F ' = ' '
    /^Build settings for action/ {
      inapp = ($0 ~ /target MPEGStreamEdit:/)
    }
    inapp && $1 ~ /TARGET_BUILD_DIR$/ { dir = $2 }
    inapp && $1 ~ /FULL_PRODUCT_NAME$/ { name = $2 }
    inapp && $1 ~ /MARKETING_VERSION$/ { ver = $2 }
    END {
      if (dir != "" && name != "") print dir "/" name
      print ver
    }
  '
)

APP=${parsed%%$'\n'*}
rest=${parsed#*$'\n'}
MARKETING_VERSION=${rest%%$'\n'*}

if [[ -z "$APP" || ! -d "$APP" ]]; then
  APP="$DERIVED/Build/Products/$CONFIG/MPEGStreamEdit.app"
fi
if [[ ! -d "$APP" ]]; then
  echo "error: built app not found at $APP" >&2
  exit 1
fi
if [[ -z "${MARKETING_VERSION:-}" ]]; then
  echo "error: could not read MARKETING_VERSION from build settings" >&2
  exit 1
fi
case "$MARKETING_VERSION" in
  *[!0-9A-Za-z._-]*)
    echo "error: unexpected MARKETING_VERSION: $MARKETING_VERSION" >&2
    exit 1
    ;;
esac

if [[ -n "$DEPS_PREFIX" ]]; then
  if [[ ! -d "$DEPS_PREFIX/lib" || ! -d "$DEPS_PREFIX/bin" ]]; then
    echo "error: --deps-prefix must contain lib/ and bin/: $DEPS_PREFIX" >&2
    exit 1
  fi
  export DEPS_PREFIX
  export ALLOW_HOST_BREW=0
  export LIBMPV_PATH="$DEPS_PREFIX/lib/libmpv.2.dylib"
  export FFMPEG_PATH="$DEPS_PREFIX/bin/ffmpeg"
  export FFPROBE_PATH="$DEPS_PREFIX/bin/ffprobe"
elif [[ -e "${FFMPEG_PATH:-/opt/homebrew/bin/ffmpeg}" ]]; then
  host_bin="${FFMPEG_PATH:-/opt/homebrew/bin/ffmpeg}"
  if command -v otool >/dev/null 2>&1 || command -v vtool >/dev/null 2>&1; then
    host_min=$( { vtool -show-build "$host_bin" 2>/dev/null || otool -l "$host_bin"; } | "$ROOT/scripts/check-minos.sh" --parse || true )
    if [[ -n "${host_min:-}" ]]; then
      oldest=$(printf '%s\n%s\n' "$MIN_MACOS" "$host_min" | sort -V | head -n 1)
      if [[ "$oldest" == "$MIN_MACOS" && "$host_min" != "$MIN_MACOS" ]]; then
        echo "error: $host_bin requires macOS $host_min, newer than --min-macos $MIN_MACOS" >&2
        echo "Pass --deps-prefix with arm64_sonoma (14) or arm64_sequoia (15) bottles. Do not bundle this Homebrew." >&2
        exit 1
      fi
    fi
  fi
fi

# Patch the plist before bundle-deps.sh signs the app. Omitting the flag
# leaves the deployment target written by Xcode (14.0) unchanged.
if [[ -n "$LS_MINIMUM_SYSTEM_VERSION" ]]; then
  plist="$APP/Contents/Info.plist"
  if [[ ! -f "$plist" ]]; then
    echo "error: Info.plist not found at $plist" >&2
    exit 1
  fi
  chmod u+w "$plist"
  if /usr/libexec/PlistBuddy -c "Print :LSMinimumSystemVersion" "$plist" >/dev/null 2>&1; then
    /usr/libexec/PlistBuddy -c "Set :LSMinimumSystemVersion $LS_MINIMUM_SYSTEM_VERSION" "$plist"
  else
    /usr/libexec/PlistBuddy -c "Add :LSMinimumSystemVersion string $LS_MINIMUM_SYSTEM_VERSION" "$plist"
  fi
  echo "Set LSMinimumSystemVersion to $LS_MINIMUM_SYSTEM_VERSION" >&2
fi

"$ROOT/scripts/bundle-deps.sh" "$APP" --sign-identity "$SIGN_IDENTITY"
codesign --verify --deep --strict "$APP"

check_args=("$ROOT/scripts/check-minos.sh" --max "$MIN_MACOS" "$APP/Contents/MacOS/MPEGStreamEdit")
shopt -s nullglob
check_args+=("$APP/Contents/Resources/bin/"*)
check_args+=("$APP/Contents/Frameworks/"*.dylib)
shopt -u nullglob
"${check_args[@]}"

mkdir -p "$ROOT/dist"
ZIP="$ROOT/dist/MPEGStreamEdit-${MARKETING_VERSION}-arm64.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
printf '%s\n' "$ZIP"
