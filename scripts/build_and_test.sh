#!/bin/bash
set -euo pipefail

export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO_ROOT"

echo "==> Generating Xcode project with XcodeGen"
xcodegen generate

echo "==> Running unit tests (Debug)"
xcodebuild \
  -project Tide.xcodeproj \
  -scheme Tide \
  -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$REPO_ROOT/.build/DerivedData" \
  test

echo "==> Building Release app"
xcodebuild \
  -project Tide.xcodeproj \
  -scheme Tide \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$REPO_ROOT/.build/DerivedData" \
  build

echo "==> Build & tests succeeded"
