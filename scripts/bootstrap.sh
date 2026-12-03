#!/usr/bin/env bash
# Checks the Mac toolchain Vulto needs and prints the exact install command
# for anything missing. Exits 0 when the machine can build the app scaffold.
# GhosttyKit itself is built by scripts/build-ghosttykit.sh, not by this script.
set -euo pipefail

fail=0

note() { printf '  %s\n' "$1"; }
ok() { printf 'ok   %s\n' "$1"; }
bad() { printf 'MISS %s\n' "$1"; fail=1; }

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Building Vulto.app requires an Apple silicon Mac."
  echo "This machine is $(uname -s) $(uname -m). Run 'swift test' for the packages."
  echo "The Vulto.app target cannot be built here."
  exit 1
fi

arch="$(uname -m)"
if [[ "$arch" != "arm64" ]]; then
  bad "CPU is $arch; the build toolchain requires an Apple silicon host. Intel Macs use the x86_64 release archive."
else
  ok "arm64"
fi

if xcode-select -p >/dev/null 2>&1; then
  devdir="$(xcode-select -p)"
  if [[ "$devdir" == *"CommandLineTools"* ]]; then
    bad "xcode-select points at Command Line Tools ($devdir)"
    note "sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer"
  else
    ok "Xcode developer dir $devdir"
  fi
else
  bad "Xcode is not selected"
  note "Install Xcode from the App Store, then: sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer"
fi

if xcodebuild -version >/dev/null 2>&1; then
  ok "xcodebuild: $(xcodebuild -version | head -n 1)"
  if xcodebuild -version | head -n 1 | grep -q 'Xcode 26'; then
    note "Xcode 26 also needs the Metal toolchain: xcodebuild -downloadComponent MetalToolchain"
  fi
else
  bad "xcodebuild failed"
fi

zig_bin="${ZIG:-zig}"
if command -v "$zig_bin" >/dev/null 2>&1; then
  zig_version="$("$zig_bin" version)"
  if [[ "$zig_version" == 0.17.0 ]]; then
    ok "zig $zig_version"
  else
    bad "zig is $zig_version; Ghostty v1.4.0 requires 0.17.0 (build.zig.zon minimum_zig_version)"
    note "The ghostty.org build table that says tip needs Zig 0.15.2 is stale for v1.4.0."
    note "curl -fL -o /tmp/zig.tar.xz https://ziglang.org/download/0.17.0/zig-aarch64-macos-0.17.0.tar.xz"
    note "mkdir -p \"\$HOME/Developer/zig-0.17.0\""
    note "tar -xJf /tmp/zig.tar.xz -C \"\$HOME/Developer/zig-0.17.0\" --strip-components=1"
    note "export PATH=\"\$HOME/Developer/zig-0.17.0:\$PATH\""
  fi
else
  bad "zig is not on PATH"
  note "Install Zig 0.17.0 from https://ziglang.org/download/0.17.0/zig-aarch64-macos-0.17.0.tar.xz"
fi

if command -v xcodegen >/dev/null 2>&1; then
  ok "xcodegen $(xcodegen --version 2>/dev/null || true)"
else
  bad "xcodegen is not installed"
  note "brew install xcodegen"
fi

if command -v swiftformat >/dev/null 2>&1; then
  ok "swiftformat"
else
  note "optional: brew install swiftformat"
fi

if command -v swiftlint >/dev/null 2>&1; then
  ok "swiftlint"
else
  note "optional: brew install swiftlint"
fi

if command -v opencode >/dev/null 2>&1; then
  ok "opencode: $(command -v opencode)"
elif [[ -x "$HOME/.opencode/bin/opencode" ]]; then
  ok "opencode: $HOME/.opencode/bin/opencode"
else
  note "opencode is not installed yet. M1 can run without it by unpacking the pinned zip."
  note "Install from https://opencode.ai/docs (do not spoof the client to call free models over HTTP)."
fi

if ! command -v brew >/dev/null 2>&1; then
  note "Homebrew was not found. gettext is the Ghostty macOS build dependency: brew install gettext"
else
  ok "brew"
  note "If the Ghostty build asks for libintl: brew install gettext"
fi

if [[ "$fail" -ne 0 ]]; then
  echo
  echo "Fix the MISS lines, then run scripts/build-ghosttykit.sh"
  exit 1
fi

echo
echo "Toolchain looks ready. Next: scripts/build-ghosttykit.sh && scripts/dev.sh"
