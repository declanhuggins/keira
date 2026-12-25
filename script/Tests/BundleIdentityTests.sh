#!/usr/bin/env bash

set -euo pipefail

if (( $# != 3 )); then
  echo "usage: $0 /path/to/Keira.app /path/to/KeiraWallpaperProvider.app debug|release" >&2
  exit 64
fi

app_bundle=$1
provider_bundle=$2
configuration=$3
identity_root="com.keiraengine.keira"

fail() {
  echo "BundleIdentityTests: $*" >&2
  exit 1
}

assert_identifier() {
  local plist=$1
  local expected=$2
  [[ -f "$plist" ]] || fail "missing Info.plist: $plist"
  local actual
  actual="$(/usr/bin/plutil -extract CFBundleIdentifier raw "$plist")"
  [[ "$actual" == "$expected" ]] ||
    fail "$plist uses $actual, expected $expected"
}

assert_identifier "$app_bundle/Contents/Info.plist" "$identity_root"
for key in NSBonjourServices NSLocalNetworkUsageDescription; do
  if /usr/bin/plutil -extract "$key" xml1 -o - "$app_bundle/Contents/Info.plist" >/dev/null 2>&1; then
    [[ "$configuration" == debug ]] || fail "unexpected $key in release build"
  else
    [[ "$configuration" == release ]] || fail "missing $key in debug build"
  fi
done
adapter="$app_bundle/Contents/Frameworks/MediaRemoteAdapter.framework"
assert_identifier "$adapter/Resources/Info.plist" "com.vandenbe.MediaRemoteAdapter"
[[ -f "$adapter/MediaRemoteAdapter" && -f "$app_bundle/Contents/Resources/mediaremote-adapter.pl" ]] ||
  fail "incomplete Now Playing installation"
[[ -s "$app_bundle/Contents/Resources/Licenses/MediaRemoteAdapter-BSD-3-Clause.txt" ]] ||
  fail "missing Now Playing license"
[[ -s "$app_bundle/Contents/Resources/Licenses/Zstandard-BSD.txt" ]] ||
  fail "missing Zstandard license"
codesign --verify --strict "$adapter" || fail "invalid Now Playing signature"
for key in CFBundleDisplayName CFBundleName CFBundleExecutable CFBundleIconName CFBundleIconFile; do
  [[ "$(plutil -extract "$key" raw "$app_bundle/Contents/Info.plist")" == Keira ]] ||
    fail "Expected Keira for $key"
done
for notice in "$app_bundle/Contents/Resources/Licenses/Keira-MIT.txt" \
    "$app_bundle/Contents/Helpers/KeiraSceneRenderer.app/Contents/Resources/Licenses/Keira-MIT.txt"; do
  if [[ -f "$notice" ]]; then
    cmp -s "$(dirname "$0")/../../LICENSE" "$notice" || fail "Keira MIT notice differs from source"
  fi
done
# Native window controls use linked-SDK checks. Do not silently ship an app
# marked as using the deployment-target SDK instead of the build toolchain SDK.
build_version="$(xcrun vtool -show-build "$app_bundle/Contents/MacOS/Keira")"
linked_sdk="$(printf '%s\n' "$build_version" | awk '$1 == "sdk" { print $2; exit }')"
minimum_os="$(printf '%s\n' "$build_version" | awk '$1 == "minos" { print $2; exit }')"
expected_sdk="$(xcrun --sdk macosx --show-sdk-version)"
[[ "$linked_sdk" == "$expected_sdk" ]] ||
  fail "host linked SDK is $linked_sdk, expected $expected_sdk for native AppKit chrome"
[[ "$(plutil -extract LSMinimumSystemVersion raw "$app_bundle/Contents/Info.plist")" == "$minimum_os" ]] ||
  fail "host minimum OS differs between Info.plist and the executable"
[[ "$minimum_os" == "26.0" ]] || fail "host minimum OS changed to $minimum_os"
[[ "$(/usr/bin/plutil -extract LSUIElement raw "$app_bundle/Contents/Info.plist")" == "true" ]] ||
  fail "host app is not configured for a Dock-free menu-bar launch"
assert_identifier \
  "$app_bundle/Contents/Resources/Keira.saver/Contents/Info.plist" \
  "$identity_root.screensaver"
assert_identifier \
  "$app_bundle/Contents/Helpers/KeiraSceneRenderer.app/Contents/Info.plist" \
  "$identity_root.scene-renderer"
assert_identifier \
  "$app_bundle/Contents/Resources/Keira_Keira.bundle/Contents/Info.plist" \
  "$identity_root.resources"

[[ ! -e "$app_bundle/Contents/Extensions/KeiraWallpaperExtension.appex" ]] ||
  fail "host app unexpectedly embeds the stable wallpaper provider"

if [[ -d "$provider_bundle" ]]; then
  assert_identifier \
    "$provider_bundle/Contents/Info.plist" \
    "$identity_root.wallpaper-provider"
  assert_identifier \
    "$provider_bundle/Contents/Extensions/KeiraWallpaperExtension.appex/Contents/Info.plist" \
    "$identity_root.wallpaper-extension"
fi

echo "BundleIdentityTests: passed"
