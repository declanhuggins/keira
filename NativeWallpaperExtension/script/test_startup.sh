#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
test_dir=$(mktemp -d)
trap 'rm -rf "$test_dir"' EXIT
swiftc -j 4 -swift-version 6 -strict-concurrency=complete -D KEIRA_PROVIDER_TESTS \
  -import-objc-header "$root/Sources/RemoteContext.h" \
  "$root"/Sources/*.swift "$root"/../Sources/Keira/Filters/*.swift \
  "$root/Tests/MovieFixture.swift" \
  "$root/Tests/WallpaperCatalogTests.swift" "$root/Tests/ProviderTests.swift" \
  "$root/Tests/WallpaperStartupTests.swift" -o "$test_dir/startup-tests"
"$test_dir/startup-tests"
