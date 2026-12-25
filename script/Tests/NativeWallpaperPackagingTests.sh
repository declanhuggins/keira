#!/usr/bin/env bash
set -euo pipefail

if (( $# != 2 )); then
  echo "usage: $0 /path/to/Keira.app /path/to/KeiraWallpaperProvider.app" >&2
  exit 64
fi

APP_BUNDLE=$1
PROVIDER_HOST=$2
APP_EXECUTABLE="$APP_BUNDLE/Contents/MacOS/Keira"
APP_PLIST="$APP_BUNDLE/Contents/Info.plist"
PROVIDER_EXECUTABLE="$PROVIDER_HOST/Contents/MacOS/KeiraWallpaperProvider"
PROVIDER_PLIST="$PROVIDER_HOST/Contents/Info.plist"
EXTENSION_BUNDLE="$PROVIDER_HOST/Contents/Extensions/KeiraWallpaperExtension.appex"
EXTENSION_EXECUTABLE="$EXTENSION_BUNDLE/Contents/MacOS/KeiraWallpaperExtension"
EXTENSION_PLIST="$EXTENSION_BUNDLE/Contents/Info.plist"
EXPECTED_APP_IDENTIFIER="com.keiraengine.keira"
EXPECTED_PROVIDER_IDENTIFIER="$EXPECTED_APP_IDENTIFIER.wallpaper-provider"
EXPECTED_EXTENSION_IDENTIFIER="$EXPECTED_APP_IDENTIFIER.wallpaper-extension"
EXPECTED_MINIMUM_VERSION="26.0"

fail() {
  echo "NativeWallpaperPackagingTests: $*" >&2
  exit 1
}

[[ -x "$APP_EXECUTABLE" ]] || fail "app executable is missing"
[[ -f "$APP_PLIST" ]] || fail "app Info.plist is missing"
[[ ! -e "$APP_BUNDLE/Contents/Extensions/KeiraWallpaperExtension.appex" ]] ||
  fail "the frequently updated Keira app must not contain the stable provider"

if [[ ! -d "$PROVIDER_HOST" ]]; then
  [[ -z "${KEIRA_RELEASE_VERSION:-}" ]] || fail "missing release wallpaper provider"
  echo "NativeWallpaperPackagingTests: passed (native macOS 26 provider not packaged)"
  exit 0
fi

cmp "$(dirname "$0")/../../LICENSE" "$EXTENSION_BUNDLE/Contents/Resources/LICENSE" || fail "missing or incorrect provider license"
[[ -x "$PROVIDER_EXECUTABLE" ]] || fail "provider host executable is missing"
[[ "$(plutil -extract CFBundleExecutable raw "$PROVIDER_PLIST")" == KeiraWallpaperProvider ]] ||
  fail "provider process name must use Keira casing"
[[ "$(plutil -extract CFBundleExecutable raw "$EXTENSION_PLIST")" == KeiraWallpaperExtension ]] ||
  fail "extension process name must use Keira casing"
[[ -f "$PROVIDER_PLIST" ]] || fail "provider host Info.plist is missing"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$PROVIDER_PLIST")" == "$EXPECTED_PROVIDER_IDENTIFIER" ]] ||
  fail "provider host bundle identifier is wrong"
[[ -x "$EXTENSION_EXECUTABLE" ]] || fail "extension executable is missing"
[[ -f "$EXTENSION_PLIST" ]] || fail "extension Info.plist is missing"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$EXTENSION_PLIST")" == "$EXPECTED_EXTENSION_IDENTIFIER" ]] ||
  fail "extension bundle identifier is wrong"
[[ "$(/usr/bin/plutil -extract CFBundlePackageType raw "$EXTENSION_PLIST")" == "XPC!" ]] ||
  fail "extension package type is wrong"
[[ "$(/usr/bin/plutil -extract EXAppExtensionAttributes.EXExtensionPointIdentifier raw "$EXTENSION_PLIST")" == "com.apple.wallpaper" ]] ||
  fail "extension point is wrong"
[[ "$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$EXTENSION_PLIST")" == "$EXPECTED_MINIMUM_VERSION" ]] ||
  fail "extension deployment target is wrong"

for app_architecture in $(/usr/bin/lipo -archs "$APP_EXECUTABLE"); do
  /usr/bin/lipo -archs "$EXTENSION_EXECUTABLE" | tr ' ' '\n' | /usr/bin/grep -qx "$app_architecture" ||
    fail "extension is missing app architecture $app_architecture"
done

minimum_versions="$(/usr/bin/vtool -show-build "$EXTENSION_EXECUTABLE" | /usr/bin/awk '$1 == "minos" { print $2 }')"
[[ -n "$minimum_versions" ]] || fail "$EXTENSION_EXECUTABLE has no macOS deployment target"
while IFS= read -r minimum_version; do
  [[ "$minimum_version" == "$EXPECTED_MINIMUM_VERSION" ]] ||
    fail "$EXTENSION_EXECUTABLE targets macOS $minimum_version, expected $EXPECTED_MINIMUM_VERSION"
done <<< "$minimum_versions"

/usr/bin/codesign --verify --strict "$EXTENSION_BUNDLE" || fail "extension signature is invalid"
/usr/bin/codesign --verify --deep --strict "$PROVIDER_HOST" || fail "provider host signature is invalid"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE" || fail "containing app signature is invalid"

ENTITLEMENTS_FILE=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/keira-wallpaper-entitlements.XXXXXX")
trap '/bin/rm -f "$ENTITLEMENTS_FILE"' EXIT
/usr/bin/codesign -d --entitlements :- "$EXTENSION_BUNDLE" > "$ENTITLEMENTS_FILE" 2>/dev/null
[[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$ENTITLEMENTS_FILE")" == "true" ]] ||
  fail "extension App Sandbox entitlement is missing"

signature_details() {
  /usr/bin/codesign -dvv "$1" 2>&1
}
signature_value() {
  local key=$1
  local artifact=$2
  signature_details "$artifact" \
    | /usr/bin/awk -F= -v key="$key" '$1 == key && !found { print $2; found = 1 }'
}

app_team="$(signature_value TeamIdentifier "$APP_BUNDLE")"
provider_team="$(signature_value TeamIdentifier "$PROVIDER_HOST")"
[[ "$provider_team" == "$app_team" ]] || fail "provider host TeamIdentifier differs from Keira"
[[ "$(signature_value TeamIdentifier "$EXTENSION_BUNDLE")" == "$provider_team" ]] ||
  fail "extension TeamIdentifier differs from Keira"

has_hardened_runtime() {
  # Drain codesign completely. With pipefail, grep -q can turn an early
  # match into a failure when codesign is still writing the remaining fields.
  signature_details "$1" | /usr/bin/grep 'flags=.*runtime' >/dev/null
}

if has_hardened_runtime "$APP_BUNDLE"; then
  has_hardened_runtime "$PROVIDER_HOST" ||
    fail "release provider host is missing hardened runtime"
  has_hardened_runtime "$EXTENSION_BUNDLE" ||
    fail "release extension is missing hardened runtime"
fi

signing_authority="$(
  signature_details "$EXTENSION_BUNDLE" \
    | /usr/bin/awk -F= '$1 == "Authority" && !found { print $2; found = 1 }'
)"
if [[ "$signing_authority" == "Apple Development:"* ]]; then
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$ENTITLEMENTS_FILE")" == "true" ]] ||
    fail "development-signed extension is missing get-task-allow; WallpaperAgent will not query it"
fi

if [[ -n "${KEIRA_RELEASE_VERSION:-}" ]]; then
  [[ "$(plutil -extract KeiraAbsoluteSceneFraming raw "$EXTENSION_PLIST")" == true ]] ||
    fail "the release provider must support absolute scene framing"
  for bundle in "$PROVIDER_HOST" "$EXTENSION_BUNDLE"; do
    [[ "$(plutil -extract CFBundleVersion raw "$bundle/Contents/Info.plist")" == "$KEIRA_RELEASE_BUILD" ]] ||
      fail "provider build does not match the app"
    [[ "$(plutil -extract CFBundleShortVersionString raw "$bundle/Contents/Info.plist")" == "$KEIRA_RELEASE_VERSION" ]] ||
      fail "provider version does not match the app"
    signature_details "$bundle" | grep -Fx "Authority=${KEIRA_SIGNING_IDENTITY:?}" >/dev/null ||
      fail "provider requires the app's Developer ID signature"
    /usr/bin/codesign -d --entitlements :- "$bundle" > "$ENTITLEMENTS_FILE" 2>/dev/null
    if /usr/libexec/PlistBuddy -c 'Print :com.apple.security.get-task-allow' "$ENTITLEMENTS_FILE" >/dev/null 2>&1; then
      fail "release provider cannot contain debug entitlements"
    fi
  done
fi

echo "NativeWallpaperPackagingTests: passed"
