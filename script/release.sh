#!/usr/bin/env bash
# A single opt-in distribution path for CI and a clean, local release checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
version="${1:-}"
if ! [[ "$version" =~ ^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]?)\.(0|[1-9][0-9]?)$ && "$version" != 0.0.0 ]]; then
  echo 'Expected a release version such as 0.1.0 (up to 999.99.99).' >&2; exit 2
fi
# Reserve builds 1–9 for earlier provider builds. The installer only upgrades.
build=$(( BASH_REMATCH[1]*10000 + BASH_REMATCH[2]*100 + BASH_REMATCH[3] + 10 ))
if [[ "${2:-}" == --print-build ]]; then echo "$build"; exit 0; fi
[[ "$(uname -m)" == arm64 && "${KEIRA_SIGNING_IDENTITY:-}" == "Developer ID Application: "* ]] ||
  { echo 'Requires Apple silicon and a Developer ID Application identity.' >&2; exit 1; }
[[ -z "$(git status --porcelain --untracked-files=normal)" ]] || { echo 'Use a clean checkout.' >&2; exit 1; }
: "${NOTARY_KEY_FILE:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"
export KEIRA_RENDERER=mit KEIRA_SCENE_FONTS=freetype
with_updates="${KEIRA_WITH_SPARKLE:-0}"
case "$with_updates" in
  1)
    : "${KEIRA_SPARKLE_PUBLIC_KEY:?}" "${SPARKLE_PRIVATE_KEY:?}"
    key="$SPARKLE_PRIVATE_KEY"
    ;;
  0) unset KEIRA_SPARKLE_PUBLIC_KEY ;;
  *) echo 'Expected KEIRA_WITH_SPARKLE=0 or 1.' >&2; exit 2 ;;
esac
unset SPARKLE_PRIVATE_KEY
export KEIRA_RELEASE_VERSION="$version" KEIRA_RELEASE_BUILD="$build"
out="$PWD/dist/release-$version"
mkdir -p dist
mkdir "$out"
python3 script/lib/source_archive.py
./script/build.sh --release --staged --build-only
app="$PWD/dist/Keira.app"
[[ ! -e "$app" ]] || { echo 'Use a fresh distribution directory.' >&2; exit 1; }
mv dist/Keira-staged.app "$app"

notarize() {
  local bundle=$1 request=$2 result=$3
  ditto -c -k --sequesterRsrc --keepParent "$bundle" "$request"
  xcrun notarytool submit "$request" --wait --key "$NOTARY_KEY_FILE" \
    --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --output-format json > "$result"
  [[ "$(plutil -extract status raw "$result")" == Accepted ]] || { cat "$result" >&2; exit 1; }
  xcrun stapler staple "$bundle"
  # The signing job uses umask 077 for secrets. Only shipped bundles should
  # be readable and traversable by other accounts in /Applications.
  chmod -RP a+rX "$bundle"
  xcrun stapler validate "$bundle"
  spctl --assess --type execute --verbose=4 "$bundle"
}

# Keep the ExtensionKit container out of Launch Services until installation.
# Staple it separately so the inert archive also works on an offline Mac.
provider_dir=$(mktemp -d "$PWD/dist/provider.XXXXXXXX")
provider="$provider_dir/KeiraWallpaperProvider.app"
mv dist/KeiraWallpaperProvider-staged.app "$provider"
./script/Tests/NativeWallpaperPackagingTests.sh "$app" "$provider"
notarize "$provider" dist/provider-notarization.zip dist/provider-notary-result.json
payload="$app/Contents/Resources/KeiraWallpaperProvider.zip"
ditto -c -k --sequesterRsrc --keepParent "$provider" "$payload"
plutil -insert KeiraWallpaperProviderSHA256 -string "$(shasum -a 256 "$payload" | awk '{print $1}')" \
  "$app/Contents/Info.plist"
codesign --force --sign "$KEIRA_SIGNING_IDENTITY" --options runtime --timestamp "$app"
codesign --verify --deep --strict --verbose=2 "$app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$version" ]]
[[ "$(plutil -extract CFBundleVersion raw "$app/Contents/Info.plist")" == "$build" ]]
[[ "$(lipo -archs "$app/Contents/MacOS/Keira")" == "arm64" ]]
[[ -s "$app/Contents/Helpers/KeiraSceneRenderer.app/Contents/Resources/Licenses/FreeType-LICENSE.txt" ]]
codesign -dv --verbose=4 "$app" 2>&1 | grep -Fx "Authority=$KEIRA_SIGNING_IDENTITY"
if codesign -d --entitlements :- "$app" 2>/dev/null | grep -q 'get-task-allow'; then exit 1; fi
./script/Tests/BundledSceneRendererTests.sh "$app" mit
if [[ "$with_updates" == 1 ]]; then
  otool -L "$app/Contents/MacOS/Keira" | grep '@rpath/Sparkle.framework/'
  [[ -s "$app/Contents/Resources/Sparkle-LICENSE" ]]
else
  [[ ! -e "$app/Contents/Frameworks/Sparkle.framework" ]]
  if otool -L "$app/Contents/MacOS/Keira" | grep -q Sparkle; then exit 1; fi
fi
# Only Sparkle needs a distributable ZIP. Always test a clean extraction.
archive="$PWD/dist/stapled-app.zip"
if [[ "$with_updates" == 1 ]]; then archive="$out/Keira-$version-macOS-arm64.zip"; fi
notarize "$app" dist/notarization.zip dist/notary-result.json
ditto -c -k --sequesterRsrc --keepParent "$app" "$archive"
# Verify the bytes a user will extract after stapling.
unpacked=$(mktemp -d "$PWD/dist/verification.XXXXXXXX")
ditto -x -k "$archive" "$unpacked"
inaccessible=$(find "$unpacked/Keira.app" \
  \( -type d ! -perm -055 -o -type f ! -perm -044 -o -type f -perm -100 ! -perm -011 \) -print)
[[ -z "$inaccessible" ]] || { echo "Inaccessible release files: $inaccessible" >&2; exit 1; }
codesign --verify --deep --strict "$unpacked/Keira.app"
xcrun stapler validate "$unpacked/Keira.app"
spctl --assess --type execute --verbose=4 "$unpacked/Keira.app"
payload="$unpacked/Keira.app/Contents/Resources/KeiraWallpaperProvider.zip"
[[ "$(shasum -a 256 "$payload" | awk '{print $1}')" == \
   "$(plutil -extract KeiraWallpaperProviderSHA256 raw "$unpacked/Keira.app/Contents/Info.plist")" ]]
ditto -x -k "$payload" "$unpacked/provider"
extracted="$unpacked/provider/KeiraWallpaperProvider.app"
[[ -d "$extracted" ]]
./script/Tests/NativeWallpaperPackagingTests.sh "$unpacked/Keira.app" "$extracted"
xcrun stapler validate "$extracted"
spctl --assess --type execute --verbose=4 "$extracted"
if [[ "$with_updates" == 1 ]]; then
  sparkle="$(./script/lib/prepare_sparkle.sh)"
  printf '%s\n' "$key" | "$sparkle/bin/generate_appcast" --ed-key-file - --maximum-deltas 0 \
    --download-url-prefix "https://github.com/declanhuggins/keira/releases/download/v$version/" "$out"
  printf '%s\n' "$key" | "$sparkle/bin/sign_update" --verify --ed-key-file - "$out/appcast.xml"
  unset key
  grep -q 'sparkle:edSignature=' "$out/appcast.xml"
  grep -Fq "v$version/$(basename "$archive")" "$out/appcast.xml"
fi

# Keep the stable GitHub Latest asset out of the Sparkle feed generator.
env -i PATH="$PATH" HOME="$HOME" TMPDIR="${TMPDIR:-/tmp}" \
  ./script/lib/build_dmg.sh "$app" "$out/Keira.dmg"
./script/lib/sign_dmg.sh "$out/Keira.dmg" "$PWD/dist/dmg-notary-result.json"
(
  python3 script/lib/source_archive.py --prefix "Keira-$version" --output "$out/Keira-$version-source.tar.gz"
  cd "$out"
  files=(Keira.dmg *.tar.gz)
  if [[ "$with_updates" == 1 ]]; then files+=("Keira-$version-macOS-arm64.zip" appcast.xml); fi
  shasum -a 256 "${files[@]}" > SHA256SUMS
  shasum -a 256 -c SHA256SUMS
)
