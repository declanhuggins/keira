#!/bin/bash
# Fetch the fixed upstream distribution, including the matching appcast tools.
set -euo pipefail
cd "$(dirname "$0")/../.."
version=2.11.0
sha=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
cache="$PWD/.build/sparkle-$version"
mkdir -p "$cache"
cd "$cache"
archive="Sparkle-$version.tar.xz"
if ! [[ -f "$archive" ]]; then
  curl --proto '=https' --proto-redir '=https' -fLsS --retry 3 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$version/$archive" -o "$archive.part"
  mv "$archive.part" "$archive"
fi
echo "$sha  $archive" | shasum -a 256 --check --status || { echo "Invalid Sparkle distribution" >&2; exit 1; }
tar -xf "$archive"
echo "$cache"
