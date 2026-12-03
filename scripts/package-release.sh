#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag=${1:?usage: package-release.sh vMAJOR.MINOR.PATCH OUTPUT_DIRECTORY}
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]] || { echo "Expected vMAJOR.MINOR.PATCH" >&2; exit 2; }
version=${tag#v}
mkdir -p "${2:?missing output directory}"
out=$(cd "$2" && pwd)
products=$(mktemp -d)
trap 'rm -rf "$products"' EXIT
framework="$PWD/Vendor/release/GhosttyKit.xcframework"
slice="$framework/$(plutil -extract AvailableLibraries.0.LibraryIdentifier raw "$framework/Info.plist")"
library="$slice/$(plutil -extract AvailableLibraries.0.LibraryPath raw "$framework/Info.plist")"
lipo "$library" -verify_arch arm64 x86_64
images="$products/images"
mkdir "$images"
xcodegen generate
for arch in arm64 x86_64; do
  xcodebuild -quiet -project Vulto.xcodeproj -scheme Vulto -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$products/$arch" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="${version%%-*}" \
    CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" GHOSTTY_SLICE="$slice" \
    GHOSTTY_LIBRARY="$library" GHOSTTY_SHARE="$PWD/Vendor/release/ghostty-share" build
  app="$products/$arch/Build/Products/Release/Vulto.app"
  [[ "$(lipo -archs "$app/Contents/MacOS/Vulto")" == "$arch" ]]
  codesign --verify --strict --deep "$app"
  staging="$products/staging-$arch"
  image="$images/vulto-$version-$arch.dmg"
  mkdir "$staging"
  ditto "$app" "$staging/Vulto.app"
  ln -s /Applications "$staging/Applications"
  hdiutil create -quiet -volname Vulto -fs HFS+ -format UDZO -srcfolder "$staging" "$image"
  hdiutil verify -quiet "$image"
done
(cd "$images" && shasum -a 256 "vulto-$version-arm64.dmg" "vulto-$version-x86_64.dmg" > SHA256SUMS)
mv "$images/"* "$out/"
