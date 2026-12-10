#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tag=${1:?usage: package-release.sh vMAJOR.MINOR.PATCH OUTPUT_DIRECTORY}
[[ "$tag" =~ ^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$ ]] || { echo "Expected vMAJOR.MINOR.PATCH" >&2; exit 2; }
version=${tag#v}
signing_identity=${VULTO_SIGNING_IDENTITY:-}
notary_profile=${VULTO_NOTARY_PROFILE:-}
if [[ -n "$signing_identity" || -n "$notary_profile" || ( "${GITHUB_ACTIONS:-}" == true && "$tag" != v0.0.2 ) ]]; then
  : "${signing_identity:?Set VULTO_SIGNING_IDENTITY to a Developer ID Application identity}"
  : "${notary_profile:?Set VULTO_NOTARY_PROFILE to a notarytool Keychain profile}"
fi
notary_args=(--keychain-profile "$notary_profile")
if [[ -n "${VULTO_SIGNING_KEYCHAIN:-}" ]]; then
  notary_args+=(--keychain "$VULTO_SIGNING_KEYCHAIN")
fi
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
# Keep the archive pin in sync with PinnedBinary in VultoCore.
opencode_version=v1.19.6
opencode_release="https://github.com/anomalyco/opencode/releases/download/$opencode_version"
curl --fail --location --silent --show-error --retry 3 \
  "https://raw.githubusercontent.com/anomalyco/opencode/$opencode_version/LICENSE" -o "$products/OpenCode-LICENSE.txt"
xcodegen generate
for arch in arm64 x86_64; do
  xcodebuild -quiet -project Vulto.xcodeproj -scheme Vulto -configuration Release \
    -destination "generic/platform=macOS" -derivedDataPath "$products/$arch" \
    ARCHS="$arch" ONLY_ACTIVE_ARCH=NO MARKETING_VERSION="${version%%-*}" \
    CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}" GHOSTTY_SLICE="$slice" \
    GHOSTTY_LIBRARY="$library" GHOSTTY_SHARE="$PWD/Vendor/release/ghostty-share" build
  app="$products/$arch/Build/Products/Release/Vulto.app"
  [[ "$(lipo -archs "$app/Contents/MacOS/Vulto")" == "$arch" ]]
  case "$arch" in
    arm64)
      asset=opencode-darwin-arm64.zip
      checksum=c0be3f34dde2fdcb31b25120f303c6ed5b69b828f16e5e0fbecff21a882adda1
      ;;
    x86_64)
      asset=opencode-darwin-x64-baseline.zip
      checksum=5f08d3f7d7555fdef8025f57aef89c5bc2448460827d4e225f815a308ce6976b
      ;;
  esac
  mkdir "$products/opencode-$arch"
  (
    cd "$products/opencode-$arch"
    curl --fail --location --silent --show-error --retry 3 "$opencode_release/$asset" -o "$asset"
    shasum -a 256 -c <<< "$checksum  $asset"
    unzip -q "$asset"
  )
  helper="$app/Contents/MacOS/opencode"
  install -m 755 "$products/opencode-$arch/opencode" "$helper"
  [[ "$(lipo -archs "$helper")" == "$arch" ]]
  cp "$products/OpenCode-LICENSE.txt" "$app/Contents/Resources/"
  if [[ -n "$signing_identity" ]]; then
    codesign --force --sign "$signing_identity" --timestamp --options runtime \
      --preserve-metadata=entitlements --identifier sh.vulto.app.opencode "$helper"
    codesign --force --sign "$signing_identity" --timestamp --options runtime \
      --entitlements Resources/Vulto.entitlements "$app"
  else
    codesign --force --sign - --options runtime --entitlements Resources/Vulto.entitlements "$app"
  fi
  codesign --verify --strict --deep "$app"
  staging="$products/staging-$arch"
  image="$images/vulto-$version-$arch.dmg"
  mkdir "$staging"
  ditto "$app" "$staging/Vulto.app"
  ln -s /Applications "$staging/Applications"
  hdiutil create -quiet -volname Vulto -fs HFS+ -format UDZO -srcfolder "$staging" "$image"
  if [[ -n "$signing_identity" ]]; then
    codesign --sign "$signing_identity" --timestamp "$image"
    xcrun notarytool submit "$image" "${notary_args[@]}" --wait --output-format json \
      | tee "$products/notary-$arch.json"
    if [[ "$(plutil -extract status raw "$products/notary-$arch.json")" != Accepted ]]; then
      submission=$(plutil -extract id raw "$products/notary-$arch.json")
      xcrun notarytool log "$submission" "${notary_args[@]}"
      exit 1
    fi
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    spctl --assess --type open --context context:primary-signature "$image"
  fi
  hdiutil verify -quiet "$image"
done
(cd "$images" && shasum -a 256 "vulto-$version-arm64.dmg" "vulto-$version-x86_64.dmg" > SHA256SUMS)
mv "$images/"* "$out/"
