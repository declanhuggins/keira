#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete -D KEIRA_RENDERER_TESTS \
  "$root/Sources/WallpaperSurfaceGeometry.swift" \
  "$root/Sources/WallpaperPresentation.swift" \
  "$root/Sources/MotionPolicy.swift" \
  "$root/Sources/WallpaperPresentationRequest.swift" \
  "$root/Sources/MoviePlayback.swift" \
  "$root/Tests/MovieFixture.swift" \
  "$root/Tests/VideoRendererTests.swift" -o "$test_dir/video-renderer-tests"
"$test_dir/video-renderer-tests"
