#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
image="${1:?Expected Keira.dmg}"
result="${2:?Expected a notary result path}"
: "${KEIRA_SIGNING_IDENTITY:?}" "${NOTARY_KEY_FILE:?}" "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER_ID:?}"
[[ "$KEIRA_SIGNING_IDENTITY" == "Developer ID Application: "* ]]
codesign --timestamp --sign "$KEIRA_SIGNING_IDENTITY" --identifier com.keiraengine.keira.installer "$image"
xcrun notarytool submit "$image" --wait --key "$NOTARY_KEY_FILE" \
  --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER_ID" --output-format json > "$result"
[[ "$(plutil -extract status raw "$result")" == Accepted ]]
xcrun stapler staple "$image"
xcrun stapler validate "$image"
codesign --verify --strict "$image"
spctl --assess --type open --context context:primary-signature --verbose=4 "$image"
hdiutil verify "$image"

# Check the files as Finder will see them without registering or opening the app.
mount="$(mktemp -d)"
trap 'hdiutil detach "$mount" -quiet; rmdir "$mount"' EXIT
hdiutil attach "$image" -readonly -nobrowse -noautoopen -mountpoint "$mount" -quiet
[[ "$(readlink "$mount/Applications")" == /Applications ]]
codesign --verify --deep --strict "$mount/Keira.app"
xcrun stapler validate "$mount/Keira.app"
spctl --assess --type execute --verbose=4 "$mount/Keira.app"
[[ "$(plutil -extract CFBundleShortVersionString raw "$mount/Keira.app/Contents/Info.plist")" == "${KEIRA_RELEASE_VERSION:?}" ]]
