#!/bin/bash
# Builds, signs with Developer ID, notarizes, staples, and packages Tide.app for distribution.
# Modeled on Crew's Scripts/release-macos.sh (sailsapp/bots).
#
# Usage: scripts/release-macos.sh <version> [build-number]
#   version       Marketing version, e.g. 0.1.0 or v0.1.0.
#   build-number  CFBundleVersion (the workflow passes the GitHub run number).
#
# Output (.build/release/dist/):
#   Tide-<version>-macOS-arm64.dmg   drag-to-Applications disk image
#   Tide-<version>-macOS-arm64.zip   ditto zip of Tide.app
#   release-status.txt               signing / notarization summary
#
# Environment:
#   TIDE_CODESIGN_IDENTITY     Developer ID Application identity. Auto-detected when unset.
#   TIDE_NOTARY_PROFILE        notarytool keychain profile on this Mac.
#   APPLE_API_KEY_PATH, APPLE_API_KEY_ID, APPLE_API_ISSUER   App Store Connect API key auth.
#   APPLE_ID, APPLE_TEAM_ID, APPLE_APP_SPECIFIC_PASSWORD     Apple ID auth.
#   TIDE_REQUIRE_NOTARIZATION  Defaults to 1: releases fail instead of shipping unnotarized.
#   TIDE_ALLOW_ADHOC           Set to 1 for a local, ad-hoc signed packaging test (never published).
#
# Everything is written under .build/release in this checkout. The script never
# installs, replaces, or quits ~/Applications/Tide.app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

VERSION="${1:-${TIDE_VERSION:-}}"
VERSION="${VERSION#v}"
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)*([.-][0-9A-Za-z.-]+)?$ ]]; then
  echo "error: invalid version '$VERSION'" >&2
  exit 2
fi
BUILD_NUMBER="${2:-${TIDE_BUILD_NUMBER:-}}"
if [[ -n "$BUILD_NUMBER" && ! "$BUILD_NUMBER" =~ ^[0-9]+(\.[0-9]+)*$ ]]; then
  echo "error: invalid build number '$BUILD_NUMBER'" >&2
  exit 2
fi

OUT="$ROOT/.build/release"
DIST="$OUT/dist"
DERIVED="$OUT/DerivedData"
APP="$DERIVED/Build/Products/Release/Tide.app"
BASE="Tide-${VERSION}-macOS-arm64"
DMG="$DIST/$BASE.dmg"
ZIP="$DIST/$BASE.zip"

rm -rf "$OUT"
mkdir -p "$DIST"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/tide-release.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

ALLOW_ADHOC="${TIDE_ALLOW_ADHOC:-0}"

find_developer_id() {
  security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' \
    | head -n 1
}

if [[ "$ALLOW_ADHOC" == "1" ]]; then
  IDENTITY="-"
else
  IDENTITY="${TIDE_CODESIGN_IDENTITY:-}"
  [[ -z "$IDENTITY" ]] && IDENTITY="$(find_developer_id)"
  if [[ -z "$IDENTITY" ]]; then
    echo "error: release signing requires a Developer ID Application identity, but none was found in the keychain." >&2
    exit 1
  fi
fi

echo "==> Generating Xcode project with XcodeGen"
xcodegen generate

echo "==> Building Tide.app $VERSION (Release, arm64)"
SIGN_ARGS=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=Z8JVT2WZAZ CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO)
if [[ "$IDENTITY" == "-" ]]; then
  SIGN_ARGS+=(CODE_SIGN_IDENTITY=-)
else
  SIGN_ARGS+=(CODE_SIGN_IDENTITY="$IDENTITY" OTHER_CODE_SIGN_FLAGS=--timestamp)
fi
VERSION_ARGS=(MARKETING_VERSION="$VERSION")
[[ -n "$BUILD_NUMBER" ]] && VERSION_ARGS+=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")

xcodebuild \
  -project Tide.xcodeproj \
  -scheme Tide \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  "${SIGN_ARGS[@]}" \
  "${VERSION_ARGS[@]}" \
  build

PLIST="$APP/Contents/Info.plist"
# Info.plist carries literal versions, so set them explicitly (as Crew's bundle script does).
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$PLIST"
if [[ -n "$BUILD_NUMBER" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$PLIST"
fi

echo "==> Signing Tide.app"
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - --entitlements Sources/Tide/Resources/Tide.entitlements --identifier com.ryanallred.tide "$APP"
else
  echo "Signing with: $IDENTITY (Hardened Runtime, secure timestamp)"
  codesign --force --options runtime --timestamp \
    --entitlements Sources/Tide/Resources/Tide.entitlements \
    --identifier com.ryanallred.tide --sign "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict --verbose=2 "$APP"

SIGNED_DEV_ID=0
SIGNATURE_DETAILS="$(codesign --display --verbose=2 "$APP" 2>&1)"
IDENTITY_USED="$(printf '%s\n' "$SIGNATURE_DETAILS" | awk '/^Authority=Developer ID Application: / && !found {print substr($0, 11); found=1}')"
[[ -n "$IDENTITY_USED" ]] && SIGNED_DEV_ID=1
if [[ "$ALLOW_ADHOC" != "1" && "$SIGNED_DEV_ID" != "1" ]]; then
  echo "error: Tide.app is not signed with a Developer ID Application certificate." >&2
  exit 1
fi
printf '%s\n' "$SIGNATURE_DETAILS" | grep -E '^(Identifier|Authority|TeamIdentifier|Runtime|Timestamp)' || true
codesign -d --entitlements :- "$APP" 2>/dev/null | grep -q 'com.apple.security.device.audio-input' \
  || { echo "error: microphone entitlement missing after signing." >&2; exit 1; }

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")"
[[ "$BUNDLE_ID" == "com.ryanallred.tide" ]] || { echo "error: unexpected bundle id $BUNDLE_ID" >&2; exit 1; }
SHORT="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
echo "Tide.app version $SHORT ($BUILD)"
[[ "$SHORT" == "$VERSION" ]] || { echo "error: version mismatch" >&2; exit 1; }

# Resolve notarization credentials.
NOTARY_ARGS=()
NOTARY_DESC="none"
if [[ -n "${TIDE_NOTARY_PROFILE:-}" ]]; then
  NOTARY_ARGS=(--keychain-profile "$TIDE_NOTARY_PROFILE")
  NOTARY_DESC="keychain profile"
elif [[ -n "${APPLE_API_KEY_PATH:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
  NOTARY_ARGS=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER")
  NOTARY_DESC="App Store Connect API key"
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
  NOTARY_ARGS=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD")
  NOTARY_DESC="Apple ID"
fi

notarize() {
  local target="$1" submit="$1"
  if [[ -d "$target" ]]; then
    submit="$WORK/$(basename "$target")-notarize.zip"
    ditto -c -k --keepParent "$target" "$submit"
  fi
  echo "==> Notarizing $(basename "$target") with $NOTARY_DESC"
  local log="$WORK/notary-$(basename "$target").log"
  xcrun notarytool submit "$submit" "${NOTARY_ARGS[@]}" --wait --timeout 45m 2>&1 | tee "$log" || true
  if ! grep -q 'status: Accepted' "$log"; then
    local id
    id="$(sed -n 's/^ *id: \([0-9a-f-]\{36\}\)$/\1/p' "$log" | head -n 1)"
    if [[ -n "$id" ]]; then
      xcrun notarytool log "$id" "${NOTARY_ARGS[@]}" || true
    fi
    echo "error: notarization of $(basename "$target") was not accepted" >&2
    exit 1
  fi
  xcrun stapler staple "$target"
  xcrun stapler validate "$target"
}

NOTARIZED=0
if [[ "$ALLOW_ADHOC" == "1" ]]; then
  echo "note: ad-hoc local test build; skipping notarization."
elif [[ ${#NOTARY_ARGS[@]} -gt 0 ]]; then
  notarize "$APP"
  NOTARIZED=1
elif [[ "${TIDE_REQUIRE_NOTARIZATION:-1}" == "1" ]]; then
  echo "error: no notarization credentials configured (TIDE_NOTARY_PROFILE, App Store Connect API key, or Apple ID)." >&2
  exit 1
else
  echo "warning: no notarization credentials configured; skipping notarization and stapling." >&2
fi

echo "==> Verifying Tide.app signature"
codesign --verify --deep --strict --verbose=2 "$APP"
if [[ "$NOTARIZED" == "1" ]]; then
  spctl --assess --type execute --verbose=4 "$APP"
fi

echo "==> Packaging $ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"

echo "==> Packaging $DMG"
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Tide.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Tide" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null

if [[ "$SIGNED_DEV_ID" == "1" ]]; then
  echo "==> Signing disk image with $IDENTITY_USED"
  codesign --force --timestamp --sign "$IDENTITY_USED" "$DMG"
  codesign --verify --verbose=2 "$DMG"
  if [[ "$NOTARIZED" == "1" ]]; then
    notarize "$DMG"
    spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG" || true
  fi
else
  codesign --force --sign - "$DMG"
fi

{
  echo "version=$VERSION"
  echo "build=$BUILD"
  echo "developer_id_signed=$SIGNED_DEV_ID"
  echo "identity=${IDENTITY_USED:-ad-hoc}"
  echo "notarized=$NOTARIZED"
  echo "notary_credentials=$NOTARY_DESC"
} > "$DIST/release-status.txt"

ls -la "$DIST"
cat "$DIST/release-status.txt"
