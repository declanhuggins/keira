#!/bin/bash
# SPDX-License-Identifier: MIT
# Build the read-only Now Playing integration from a pinned upstream release.
# Keep the BSD source and outputs outside Keira's native source archive.
set -euo pipefail
cd "$(dirname "$0")/../.."
version=0.9.1
digest=f8f5e10fe179740d33fe5f70742e8fd042a2879241877e750be6c74c13a0e385
cache="$PWD/.build/now-playing"
mkdir -p "$cache"
key="$(shasum -a 256 script/lib/prepare_now_playing.sh | cut -c1-12)"
out="$cache/$version-$key-$(xcrun --sdk macosx --show-sdk-version)"
if [[ -f "$out/MediaRemoteAdapter.framework/MediaRemoteAdapter" && -f "$out/mediaremote-adapter.pl" && -f "$out/LICENSE" ]]; then
  echo "$out"
  exit 0
fi
command -v cmake >/dev/null || { echo 'Building the Now Playing adapter requires CMake.' >&2; exit 1; }
work="$(mktemp -d "$cache/.build.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
file="mediaremote-adapter-$version.tar.gz"
if [[ -f "$cache/$file" ]]; then
  cp "$cache/$file" "$work/$file"
else
  curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --max-time 90 \
    "https://codeload.github.com/ungive/mediaremote-adapter/tar.gz/refs/tags/v$version" -o "$work/$file"
fi
echo "$digest  $work/$file" | shasum -a 256 -c - >&2
tar -xzf "$work/$file" -C "$work"
mv -f "$work/$file" "$cache/$file"
src="$work/mediaremote-adapter-$version"
cmake -S "$src" -B "$work/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON -DCMAKE_INSTALL_NAME_DIR=@rpath >&2
cmake --build "$work/build" --target MediaRemoteAdapter --parallel 4 >&2
mkdir "$work/result"
cp "$src/LICENSE" "$src/bin/mediaremote-adapter.pl" "$work/result/"
ditto "$work/build/MediaRemoteAdapter.framework" "$work/result/MediaRemoteAdapter.framework"
if [[ ! -d "$out" ]]; then mv "$work/result" "$out"; fi
echo "$out"
