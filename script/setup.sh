#!/usr/bin/env bash

set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repository_root="$(cd "$script_directory/.." && pwd -P)"

fail() {
  printf 'Keira setup: %s\n' "$*" >&2
  exit 1
}

require_command() {
  local command_name=$1
  local install_hint=$2
  command -v "$command_name" >/dev/null 2>&1 ||
    fail "$command_name is required. $install_hint"
}

version_at_least() {
  local actual=$1
  local required=$2
  local actual_major=${actual%%.*}
  local actual_remainder=${actual#*.}
  local actual_minor=${actual_remainder%%.*}
  local required_major=${required%%.*}
  local required_remainder=${required#*.}
  local required_minor=${required_remainder%%.*}

  (( actual_major > required_major ||
     (actual_major == required_major && actual_minor >= required_minor) ))
}

[[ "$(uname -s)" == "Darwin" ]] ||
  fail "the native application requires macOS 26 or newer"
macos_version="$(sw_vers -productVersion)"
version_at_least "$macos_version" "26.0" ||
  fail "macOS 26 or newer is required (found $macos_version)"

require_command xcode-select "Install full Xcode with the macOS 26 SDK or later."
require_command xcrun "Install full Xcode with the macOS 26 SDK or later."
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  elif [[ -d /Applications/Xcode-beta.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
  else
    fail "a full Xcode installation is required"
  fi
fi

xcrun --sdk macosx --find xcodebuild >/dev/null 2>&1 || fail "Select full Xcode with xcode-select or DEVELOPER_DIR."
require_command swift "Install the Swift 6 toolchain with Xcode."
source "$repository_root/script/lib/renderer_selection.sh"
select_keira_renderer "$repository_root"
cmake_minimum=3.15
if [[ "$RENDERER_MODE" == compatibility ]]; then cmake_minimum=3.25; fi
require_command cmake "Install CMake $cmake_minimum or newer for the Now Playing adapter and renderer."
cmake_version="$(cmake --version | sed -nE 's/^cmake version ([0-9]+\.[0-9]+(\.[0-9]+)?).*/\1/p' | head -n 1)"
[[ -n "$cmake_version" ]] || fail "could not determine the CMake version"
version_at_least "$cmake_version" "$cmake_minimum" || fail "CMake $cmake_minimum or newer is required (found $cmake_version)"
require_command node "Install Node.js 20 or newer for Companion/."

swift_version="$(swift --version | sed -nE 's/.*Apple Swift version ([0-9]+\.[0-9]+).*/\1/p' | head -n 1)"
node_version="$(node --version | sed -E 's/^v//')"

[[ -n "$swift_version" ]] || fail "could not determine the Swift version"
version_at_least "$swift_version" "6.0" || fail "Swift 6.0 or newer is required (found $swift_version)"
version_at_least "$node_version" "20.0" || fail "Node.js 20 or newer is required (found $node_version)"

cd "$repository_root"
swift package resolve
./script/lib/build_scene_renderer.sh prepare
swift build

for source_file in Companion/src/*.js Companion/test/*.js; do
  node --check "$source_file"
done

printf 'Keira setup complete (Swift %s, CMake %s, Node %s).\n' \
  "$swift_version" "$cmake_version" "$node_version"
