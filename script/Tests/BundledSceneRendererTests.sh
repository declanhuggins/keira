#!/usr/bin/env bash

set -euo pipefail

if (( $# < 1 || $# > 2 )); then
  echo "usage: $0 /path/to/Keira.app" >&2
  exit 2
fi

app_bundle=$1
mode="${2:-}"
if [[ -z "$mode" ]]; then
  source "$(dirname "$0")/../renderer_selection.sh"
  select_keira_renderer "$(cd "$(dirname "$0")/../.." && pwd)"
  mode="$RENDERER_MODE"
fi
host_executable="$app_bundle/Contents/MacOS/Keira"
renderer_bundle="$app_bundle/Contents/Helpers/KeiraSceneRenderer.app"
renderer_executable="$renderer_bundle/Contents/MacOS/KeiraSceneRenderer"
renderer_resources="$renderer_bundle/Contents/Resources"
renderer_plist="$renderer_bundle/Contents/Info.plist"

fail() {
  echo "BundledSceneRendererTests: $*" >&2
  exit 1
}

[[ -x "$host_executable" ]] || fail "host executable is missing"
[[ "$(plutil -extract CFBundleExecutable raw "$renderer_plist")" == KeiraSceneRenderer ]] ||
  fail "renderer executable name is wrong"
[[ -x "$renderer_executable" ]] || fail "nested renderer executable is missing"
[[ "$(find "$renderer_bundle/Contents/MacOS" -mindepth 1 -maxdepth 1 | wc -l | tr -d '[:space:]')" == "1" ]] ||
  fail "renderer Contents/MacOS contains build sidecars"
[[ "$(tr -d '[:space:]' < "$renderer_resources/KEIRASceneProviderProtocolVersion")" == "1" ]] ||
  fail "renderer protocol marker is missing or unsupported"
/usr/bin/python3 -c 'import json,sys; json.load(open(sys.argv[1], encoding="utf-8"))' \
  "$renderer_resources/KeiraSceneRenderer.json" ||
  fail "renderer component manifest is invalid"

[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$renderer_plist")" == "com.keiraengine.keira.scene-renderer" ]] ||
  fail "renderer bundle identifier is wrong"
[[ "$(/usr/bin/plutil -extract LSUIElement raw "$renderer_plist")" == "true" ]] ||
  fail "renderer is not an LSUIElement helper"
[[ "$(/usr/bin/plutil -extract LSMinimumSystemVersion raw "$renderer_plist")" == "14.0" ]] ||
  fail "renderer deployment target does not match Keira"

for key in CFBundleName CFBundleDisplayName; do
  [[ "$(/usr/bin/plutil -extract "$key" raw "$renderer_plist")" == "Keira Scene Renderer" ]] ||
    fail "Unexpected scene renderer $key"
done

for host_architecture in $(/usr/bin/lipo -archs "$host_executable"); do
  /usr/bin/lipo -archs "$renderer_executable" | tr ' ' '\n' | /usr/bin/grep -qx "$host_architecture" ||
    fail "renderer is missing host architecture $host_architecture"
done

[[ "$(find "$app_bundle/Contents/Helpers" -mindepth 1 -maxdepth 1 -name '*.app' | wc -l | tr -d ' ')" == 1 ]] ||
  fail "unexpected helper application"
[[ -s "$app_bundle/Contents/Resources/Licenses/Keira-MIT.txt" ]] || fail "Missing Keira license"
[[ -s "$app_bundle/Contents/Resources/Licenses/WallpaperExtension-MIT.txt" ]] || fail "Missing extension notice"
/usr/bin/codesign --verify --deep --strict "$renderer_bundle"
/usr/bin/codesign --verify --deep --strict "$app_bundle"
renderer_entitlements="$(/usr/bin/codesign -d --entitlements - "$renderer_bundle" 2>/dev/null || true)"
case "$mode" in
  compatibility)
    [[ -f "$renderer_resources/Licenses/KEIRA-Scene-Renderer-GPL-3.0.txt" ]] ||
      fail "renderer GPL license is missing"
    [[ -f "$renderer_resources/Licenses/Upstream-Apache-2.0.txt" ]] ||
      fail "upstream Apache license is missing"
    [[ -f "$renderer_resources/Licenses/THIRD_PARTY_NOTICES.md" ]] ||
      fail "renderer third-party notices are missing"

    [[ "$renderer_entitlements" == *"[Key] com.apple.security.cs.allow-jit"* \
      && "$renderer_entitlements" == *"[Bool] true"* ]] ||
        fail "renderer JIT entitlement is missing"
    ;;
  mit)
    [[ -s "$renderer_resources/Licenses/Keira-MIT.txt" ]] || fail "Missing renderer MIT license"
    [[ "$(plutil -extract license raw "$renderer_resources/KeiraSceneRenderer.json")" == MIT ]] ||
      fail "Unexpected renderer license"
    [[ "$renderer_entitlements" != *com.apple.security.cs.allow-jit* ]] ||
      fail "The MIT renderer requires no JIT entitlement"
    ;;
  *) fail "Unknown renderer mode" ;;
esac
echo "BundledSceneRendererTests: passed"
