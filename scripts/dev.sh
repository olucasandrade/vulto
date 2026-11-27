#!/usr/bin/env bash
# Linux and CI: swift test.
# Mac, after GhosttyKit is vendored: regenerate the Xcode project and build Vulto.app.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Not macOS. Building and testing the Swift packages only."
  swift test
  exit 0
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is missing. brew install xcodegen"
  exit 1
fi

xcodegen generate
xcodebuild \
  -project Vulto.xcodeproj \
  -scheme Vulto \
  -destination 'platform=macOS,arch=arm64' \
  -configuration Debug \
  VULTO_SKIP_GHOSTTY="${VULTO_SKIP_GHOSTTY:-0}" \
  build
swift test
