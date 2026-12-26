#!/usr/bin/env bash
# SwiftPM extracts constant values but a manually assembled .app must package them.
set -euo pipefail
cd "$(dirname "$0")/../.."
dest="$1"
config="$2"
arch="$(uname -m)"
mode=Debug
[[ "$config" != release ]] || mode=Release
objects="$PWD/.build/out/Intermediates.noindex/Keira.build/$mode/Keira-p.build/Objects-normal/$arch"
tool="$(xcrun --find appintentsmetadataprocessor)"
list=$(mktemp)
trap 'rm -f "$list"' EXIT
if [[ -s "$objects/WallpaperIntents.swiftconstvalues" ]]; then
  printf '%s\n' "$objects/WallpaperIntents.swiftconstvalues" > "$list"
elif [[ -s "$objects/Keira-primary.swiftconstvalues" ]]; then
  printf '%s\n' "$objects/Keira-primary.swiftconstvalues" > "$list"
else
  echo "Missing App Intents build metadata in $objects" >&2
  exit 1
fi
"$tool" --toolchain-dir "$(dirname "$(dirname "$(dirname "$tool")")")" \
  --module-name Keira --sdk-root "$(xcrun --sdk macosx --show-sdk-path)" \
  --xcode-version "$(xcodebuild -version | awk '/Build version/ {print $NF}')" \
  --platform-family macOS --deployment-target 26.0 --target-triple "$arch-apple-macos26.0" \
  --output "$dest" --source-file-list "$objects/Keira.SwiftFileList" \
  --swift-const-vals-list "$list" --force --deployment-aware-processing
test -s "$dest/Metadata.appintents/extract.actionsdata"
