#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
  "$root/Sources/WallpaperSurfaceGeometry.swift" \
  "$root/Sources/WallpaperPresentation.swift" \
  "$root/Tests/WallpaperSurfaceGeometryTests.swift" -o "$test_dir/geometry-tests"
"$test_dir/geometry-tests"
