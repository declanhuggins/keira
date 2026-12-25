#!/usr/bin/env bash

set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repository_root="$(cd "$script_directory/../.." && pwd -P)"
configuration="Debug"
skip_core_tests=false

while (( $# > 0 )); do
  case "$1" in
    --configuration)
      shift
      if (( $# == 0 )) || [[ "$1" != "Debug" && "$1" != "Release" ]]; then
        echo "--configuration requires Debug or Release" >&2
        exit 64
      fi
      configuration="$1"
      ;;
    --skip-core-tests)
      skip_core_tests=true
      ;;
    *)
      echo "usage: $0 [--configuration Debug|Release] [--skip-core-tests]" >&2
      exit 64
      ;;
  esac
  shift
done

if [[ -z "${DEVELOPER_DIR:-}" && "$(/usr/bin/xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  elif [[ -d /Applications/Xcode-beta.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
  else
    echo "A full Xcode installation with the iOS SDK is required." >&2
    exit 1
  fi
fi

project="$repository_root/iOS/KeiraiOS.xcodeproj"
scheme="KeiraiOS"
derived_data="$repository_root/.build/ios-derived-data"

if [[ "$skip_core_tests" == false ]]; then
  printf '%s\n' '==> Running portable iOS core tests'
  swift test --package-path "$repository_root/iOS"
fi

simulator_action="build-for-testing"
simulator_description="application and test bundle"
if [[ "$configuration" == "Release" ]]; then
  simulator_action="build"
  simulator_description="Release application"
fi

printf '==> Compiling the iOS %s\n' "$simulator_description"
xcodebuild -quiet \
  -project "$project" \
  -scheme "$scheme" \
  -configuration "$configuration" \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$derived_data" \
  CODE_SIGNING_ALLOWED=NO \
  "$simulator_action"

printf '%s\n' '==> Compiling for a generic iOS device'
xcodebuild -quiet \
  -project "$project" \
  -scheme "$scheme" \
  -configuration "$configuration" \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$derived_data-device" \
  CODE_SIGNING_ALLOWED=NO \
  build

printf 'Keira iOS %s validation passed.\n' "$configuration"
