#!/bin/bash
# CI equivalent of scripts/build_and_test.sh. Uses ad-hoc signing and a separate
# output directory; never installs or launches the user's installed Tide app.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"

CI_DIR="$REPO_ROOT/.build/ci"
rm -rf "$CI_DIR/Tests.xcresult" "$CI_DIR/logs" "$CI_DIR/artifacts"
mkdir -p "$CI_DIR/logs"

COMMON=(
  -project Tide.xcodeproj
  -scheme Tide
  -destination 'platform=macOS,arch=arm64'
  -derivedDataPath "$CI_DIR/DerivedData"
  CODE_SIGN_STYLE=Manual
  CODE_SIGN_IDENTITY=-
  DEVELOPMENT_TEAM=
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
)

echo "==> Generating Xcode project with XcodeGen"
xcodegen generate

echo "==> Running unit tests (Debug)"
xcodebuild "${COMMON[@]}" \
  -configuration Debug \
  -resultBundlePath "$CI_DIR/Tests.xcresult" \
  test 2>&1 | tee "$CI_DIR/logs/tests.log"

echo "==> Building Release app"
xcodebuild "${COMMON[@]}" \
  -configuration Release \
  build 2>&1 | tee "$CI_DIR/logs/release.log"

echo "==> Verifying Release app"
codesign --verify --deep --strict "$CI_DIR/DerivedData/Build/Products/Release/Tide.app"
codesign -d --entitlements :- "$CI_DIR/DerivedData/Build/Products/Release/Tide.app"

echo "==> CI build & tests succeeded"
