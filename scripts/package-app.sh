#!/bin/bash
# Build MPEGStreamEdit, bundle libmpv/ffmpeg/ffprobe, and zip the .app.
# Usage: scripts/package-app.sh [--configuration Debug|Release] [--sign-identity <id>]
set -euo pipefail

usage() {
  echo "Usage: scripts/package-app.sh [--configuration Debug|Release] [--sign-identity <id>]" >&2
  exit 2
}

CONFIG="Release"
SIGN_IDENTITY="-"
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
xcodebuild \
  -project "$ROOT/App/MPEGStreamEdit.xcodeproj" \
  -scheme MPEGStreamEdit \
  -destination 'platform=macOS' \
  -configuration "$CONFIG" \
  -derivedDataPath "$DERIVED" \
  build

settings=$(
  xcodebuild \
    -project "$ROOT/App/MPEGStreamEdit.xcodeproj" \
    -scheme MPEGStreamEdit \
    -destination 'platform=macOS' \
    -configuration "$CONFIG" \
    -derivedDataPath "$DERIVED" \
    -showBuildSettings
) || exit 1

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

"$ROOT/scripts/bundle-deps.sh" "$APP" --sign-identity "$SIGN_IDENTITY"
codesign --verify --deep --strict "$APP"

mkdir -p "$ROOT/dist"
ZIP="$ROOT/dist/MPEGStreamEdit-${MARKETING_VERSION}-arm64.zip"
rm -f "$ZIP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
printf '%s\n' "$ZIP"
