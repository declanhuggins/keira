#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
swiftc -swift-version 6 -strict-concurrency=complete \
  "$root/Sources/CodableShims.swift" \
  "$root/Sources/PathSafety.swift" \
  "$root/Sources/SettingsProvider.swift" \
  "$root/Sources/VideoLibrary.swift" \
  "$root/Sources/WallpaperChoiceRequest.swift" \
  "$root/Sources/WallpaperPresentationRequest.swift" \
  "$root/Sources/PlaybackPolicy.swift" \
  "$root/Tests/WallpaperCatalogTests.swift" \
  "$root/Tests/WallpaperStartupTests.swift" -o "$test_dir/startup-tests"
"$test_dir/startup-tests"

# NSXPC rejects a scalar BOOL here before the handler can run.
xcrun clang -fsyntax-only -fblocks -Werror \
  -Wno-nullability-completeness -I "$root/Sources" -x objective-c - <<'OBJC'
#import "KeiraWallpaperExtension-Bridging-Header.h"
void checkDownloadReply(id<WallpaperExtensionXPCProtocol> provider) {
    [provider isChoiceDownloadedWith:nil reply:^(NSNumber *downloaded, NSError *error) {}];
}
OBJC
