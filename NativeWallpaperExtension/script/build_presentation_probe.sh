#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
bundle="$root/dist/PresentationProbe.app"
mkdir -p "$bundle/Contents/MacOS"
cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.keiraengine.presentation-probe</string>
<key>CFBundleExecutable</key><string>PresentationProbe</string>
<key>CFBundleName</key><string>Keira Presentation Verification</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>26.0</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -strict-concurrency=complete \
  -import-objc-header "$root/Sources/RemoteContext.h" \
  "$root/Sources/WallpaperSurfaceGeometry.swift" \
  "$root/Sources/WallpaperPresentation.swift" \
  "$root/Sources/MotionPolicy.swift" \
  "$root/Sources/WallpaperPresentationRequest.swift" \
  "$root/Sources/MoviePlayback.swift" \
  "$root/Tests/WallpaperPresentationProbe.swift" \
  -o "$bundle/Contents/MacOS/PresentationProbe"
codesign --force --sign - "$bundle"
printf 'Built compositor fixture: %s\n' "$bundle"
