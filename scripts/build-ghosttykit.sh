#!/usr/bin/env bash
# Builds GhosttyKit.xcframework from the pinned third_party/ghostty submodule
# and copies it to Vendor/GhosttyKit.xcframework. macOS arm64 only.
#
# Pin: Ghostty v1.4.0, commit 83fb95624b0439ee660c2679b43b38c8b63769cd, Zig 0.17.0.
# Flags come from src/build/Config.zig at that commit:
#   -Demit-xcframework=true
#   -Demit-macos-app=false     required, because the default turns the app ON
#                              whenever the xcframework is requested
#   -Dxcframework-target=native   host slice; use --universal for both Mac architectures
#   -Doptimize=ReleaseFast
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
ghostty="$root/third_party/ghostty"
target=native
vendor="$root/Vendor"
if [[ $# == 1 && $1 == --universal ]]; then
  target=universal
  vendor="$root/Vendor/release"
elif [[ $# != 0 ]]; then
  echo "usage: $0 [--universal]" >&2
  exit 2
fi
expected_commit="83fb95624b0439ee660c2679b43b38c8b63769cd"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "GhosttyKit is a macOS xcframework. This script cannot run on $(uname -s)."
  exit 1
fi
if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Refusing to build on $(uname -m). the build toolchain requires an Apple silicon host."
  echo "A Rosetta zig binary produces the wrong slice and the failure looks like a missing module."
  exit 1
fi

if [[ ! -f "$ghostty/build.zig.zon" ]]; then
  echo "Missing $ghostty. From the repo root run:"
  echo "  git submodule update --init --depth 1 third_party/ghostty"
  exit 1
fi

commit="$(git -C "$ghostty" rev-parse HEAD)"
if [[ "$commit" != "$expected_commit" ]]; then
  echo "Ghostty submodule is $commit, expected $expected_commit (v1.4.0)."
  echo "Do not build tip. Check out the pinned commit first."
  exit 1
fi

zig_bin="${ZIG:-zig}"
if ! command -v "$zig_bin" >/dev/null 2>&1; then
  echo "zig 0.17.0 is not on PATH. See scripts/bootstrap.sh."
  exit 1
fi
zig_version="$("$zig_bin" version)"
if [[ "$zig_version" != 0.17.0 ]]; then
  echo "zig is $zig_version; this pin needs 0.17.0 exactly until a patch release is verified."
  exit 1
fi

if ! xcode-select -p | grep -Eq '/Xcode[^/]*\.app/Contents/Developer/?$'; then
  echo "xcode-select is not pointing at Xcode.app. bootstrap.sh explains the switch."
  exit 1
fi

cd "$ghostty"
echo "Building GhosttyKit with $("$zig_bin" version) from $commit"
"$zig_bin" build \
  -Demit-xcframework=true \
  -Demit-macos-app=false \
  -Dxcframework-target="$target" \
  -Doptimize=ReleaseFast

# out_path in src/build/GhosttyXCFramework.zig is macos/GhosttyKit.xcframework.
# The install step also publishes resources under zig-out/share. Search both
# so a future layout change fails with the list of candidates instead of a
# silent empty copy. TODO(verify) on the first Mac build that zig-out/share
# contains terminfo/78/xterm-ghostty and ghostty/shell-integration.
candidates=(
  "$ghostty/macos/GhosttyKit.xcframework"
  "$ghostty/zig-out/macos/GhosttyKit.xcframework"
  "$ghostty/zig-out/GhosttyKit.xcframework"
)
found=""
for candidate in "${candidates[@]}"; do
  if [[ -d "$candidate" ]]; then
    found="$candidate"
    break
  fi
done
if [[ -z "$found" ]]; then
  echo "GhosttyKit.xcframework was not in:"
  printf '  %s\n' "${candidates[@]}"
  echo "Look at src/build/GhosttyXCFramework.zig and src/build/XCFrameworkStep.zig in the submodule."
  exit 1
fi

rm -rf "$vendor/GhosttyKit.xcframework"
mkdir -p "$vendor"
cp -R "$found" "$vendor/GhosttyKit.xcframework"

if [[ -d "$ghostty/zig-out/share" ]]; then
  rm -rf "$vendor/ghostty-share"
  mkdir -p "$vendor/ghostty-share"
  cp -R "$ghostty/zig-out/share/." "$vendor/ghostty-share/"
fi

echo "Vendored $vendor/GhosttyKit.xcframework"
echo "Resources (if the build emitted them): $vendor/ghostty-share"
echo "Next: scripts/dev.sh"
echo "M0 copies ghostty-share into Vulto.app/Contents/Resources/ghostty so shell integration and terminfo resolve."
