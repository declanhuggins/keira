#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT_DIR/KEIRAWallpaperExtension.xcodeproj"
PRODUCTS="$ROOT_DIR/dist"
PRODUCT="$PRODUCTS/KEIRAWallpaperExtension.appex"
CONFIGURATION="${1:-Release}"
SIGNING_IDENTITY="${KEIRA_SIGNING_IDENTITY:-}"
MIN_SYSTEM_VERSION="26.0"

if [[ -z "$SIGNING_IDENTITY" ]]; then
  SIGNING_IDENTITY=$(
    /usr/bin/security find-identity -v -p codesigning 2>/dev/null \
      | /usr/bin/awk -F'"' '$2 ~ /^Apple Development:/ && !found { print $2; found = 1 }'
  )
fi
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"

if [[ "$CONFIGURATION" != "Debug" && "$CONFIGURATION" != "Release" ]]; then
  echo "usage: $0 [Debug|Release]" >&2
  exit 64
fi

if [[ -z "${DEVELOPER_DIR:-}" && "$(/usr/bin/xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  elif [[ -d /Applications/Xcode-beta.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
  else
    echo "A full Xcode 17+ installation is required to build the private wallpaper extension." >&2
    exit 69
  fi
fi

rm -rf "$PRODUCTS"
mkdir -p "$PRODUCTS"
xcodebuild \
  -project "$PROJECT" \
  -target KEIRAWallpaperExtension \
  -configuration "$CONFIGURATION" \
  CONFIGURATION_BUILD_DIR="$PRODUCTS" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY='' \
  MACOSX_DEPLOYMENT_TARGET="$MIN_SYSTEM_VERSION" \
  build

CODESIGN_ARGUMENTS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$CONFIGURATION" == "Release" ]]; then
  CODESIGN_ARGUMENTS+=(--options runtime)
fi
# Apple Development signatures are local, short-lived credentials and do not
# reliably receive a secure timestamp (notably with beta Xcode toolchains).
# Distribution identities still require one for Gatekeeper/notarization.
if [[ "$SIGNING_IDENTITY" != "-" && "$SIGNING_IDENTITY" != "Apple Development:"* ]]; then
  CODESIGN_ARGUMENTS+=(--timestamp)
fi

EXTENSION_ENTITLEMENTS="$ROOT_DIR/KEIRAWallpaperExtension.entitlements"
GENERATED_ENTITLEMENTS=""
if [[ "$SIGNING_IDENTITY" == "Apple Development:"* ]]; then
  GENERATED_ENTITLEMENTS=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/keira-extension-entitlements.XXXXXX")
  /bin/cp "$EXTENSION_ENTITLEMENTS" "$GENERATED_ENTITLEMENTS"
  /usr/libexec/PlistBuddy \
    -c 'Add :com.apple.security.get-task-allow bool true' \
    "$GENERATED_ENTITLEMENTS"
  EXTENSION_ENTITLEMENTS="$GENERATED_ENTITLEMENTS"
fi
cleanup() {
  [[ -z "$GENERATED_ENTITLEMENTS" ]] || /bin/rm -f "$GENERATED_ENTITLEMENTS"
}
trap cleanup EXIT

/usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" \
  --entitlements "$EXTENSION_ENTITLEMENTS" \
  "$PRODUCT"
/usr/bin/codesign --verify --strict "$PRODUCT"
/usr/bin/cmp "$ROOT_DIR/../LICENSE" "$PRODUCT/Contents/Resources/LICENSE"
/usr/bin/cmp "$ROOT_DIR/PHOSPHENE-LICENSE" "$PRODUCT/Contents/Resources/PHOSPHENE-LICENSE"
/usr/bin/plutil -extract CFBundleDisplayName raw "$PRODUCT/Contents/Info.plist" \
  | /usr/bin/grep -qx 'Keira Wallpaper Extension'
/usr/bin/plutil -extract EXAppExtensionAttributes.EXExtensionPointIdentifier raw "$PRODUCT/Contents/Info.plist" \
  | /usr/bin/grep -qx 'com.apple.wallpaper'
/usr/bin/plutil -extract CFBundleIdentifier raw "$PRODUCT/Contents/Info.plist" \
  | /usr/bin/grep -qx 'com.keiraengine.keira.wallpaper-extension'
/usr/bin/plutil -extract CFBundlePackageType raw "$PRODUCT/Contents/Info.plist" \
  | /usr/bin/grep -qx 'XPC!'
/usr/bin/plutil -extract LSMinimumSystemVersion raw "$PRODUCT/Contents/Info.plist" \
  | /usr/bin/grep -qx "$MIN_SYSTEM_VERSION"
/usr/bin/lipo -archs "$PRODUCT/Contents/MacOS/KEIRAWallpaperExtension" \
  | /usr/bin/grep -q 'arm64'
MINIMUM_VERSIONS="$(/usr/bin/vtool -show-build "$PRODUCT/Contents/MacOS/KEIRAWallpaperExtension" \
  | /usr/bin/awk '$1 == "minos" { print $2 }')"
[[ -n "$MINIMUM_VERSIONS" ]]
while IFS= read -r minimum_version; do
  [[ "$minimum_version" == "$MIN_SYSTEM_VERSION" ]]
done <<< "$MINIMUM_VERSIONS"
ENTITLEMENTS="$(/usr/bin/codesign -d --entitlements :- "$PRODUCT" 2>/dev/null)"
[[ "$ENTITLEMENTS" == *'<key>com.apple.security.app-sandbox</key>'* ]]
[[ "$ENTITLEMENTS" == *'<true/>'* ]]

echo "Built native wallpaper extension: $PRODUCT"
