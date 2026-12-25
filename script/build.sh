#!/usr/bin/env bash
set -euo pipefail

MODE="--build-only"
CONFIGURATION="debug"
STAGED_BUILD=false
APP_NAME="Keira"
BUNDLE_ID="com.keiraengine.keira"
MIN_SYSTEM_VERSION="26.0"
SIGNING_IDENTITY="${KEIRA_SIGNING_IDENTITY:-}"

while (( $# > 0 )); do
  case "$1" in
    run|--debug|debug|--logs|logs|--telemetry|telemetry|--verify|verify|--build-only)
      MODE="$1"
      ;;
    --staged)
      STAGED_BUILD=true
      ;;
    --configuration)
      shift
      if (( $# == 0 )) || [[ "$1" != "debug" && "$1" != "release" ]]; then
        echo "--configuration requires debug or release" >&2
        exit 2
      fi
      CONFIGURATION="$1"
      ;;
    --release)
      CONFIGURATION="release"
      ;;
    *)
      echo "usage: $0 [run|--build-only|--debug|--logs|--telemetry|--verify] [--configuration debug|release|--release] [--staged]" >&2
      exit 2
      ;;
  esac
  shift
done

if [[ -n "${KEIRA_PRIVATE_STAGE+x}" && ( "$MODE" != "--build-only" || "$STAGED_BUILD" != true ) ]]; then
  echo "A private stage requires --build-only --staged." >&2
  exit 2
fi

if [[ -z "$SIGNING_IDENTITY" ]]; then
  SIGNING_IDENTITY=$(
    /usr/bin/security find-identity -v -p codesigning 2>/dev/null \
      | /usr/bin/awk -F'"' '$2 ~ /^Apple Development:/ && !found { print $2; found = 1 }'
  )
fi
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
export KEIRA_SIGNING_IDENTITY="$SIGNING_IDENTITY"

if [[ "$STAGED_BUILD" == true && "$MODE" != "--build-only" ]]; then
  echo "--staged requires --build-only" >&2
  exit 2
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
if [[ -n "${KEIRA_PRIVATE_STAGE+x}" ]]; then
  # Accept only a freshly reserved child of this checkout's dist directory.
  # Do not allow an environment variable to redirect the builder's rm -rf.
  keira_stage_output() {
    local dist="$1" name="$2" mode="$3" staged="$4" target
    [[ "$mode" == --build-only && "$staged" == true ]] || return 1
    [[ "$name" =~ ^\.keira-live\.[a-zA-Z0-9]{8}$ ]] || return 1
    target="$dist/$name"
    [[ -d "$target" && -O "$target" && ! -L "$target" ]] || return 1
    local item
    for item in Keira-staged.app KeiraWallpaperProvider-staged.app; do
      [[ ! -e "$target/$item" && ! -L "$target/$item" ]] || return 1
    done
    printf '%s\n' "$target"
  }

  DIST_DIR="$(keira_stage_output "$DIST_DIR" "$KEIRA_PRIVATE_STAGE" "$MODE" "$STAGED_BUILD")" || {
    echo "Keira requires an unused, private build stage under dist/." >&2
    exit 1
  }
fi

live_wallpaper_processes() {
  local process_name
  for process_name in "$APP_NAME" KEIRA KeiraSceneRenderer KEIRASceneRenderer; do
    if /usr/bin/pgrep -x "$process_name" >/dev/null 2>&1; then
      echo "$process_name"
    fi
  done
}

RUNNING_WALLPAPER_PROCESSES="$(live_wallpaper_processes)"
if [[ "$MODE" != "--build-only" && -n "$RUNNING_WALLPAPER_PROCESSES" ]]; then
  echo "Refusing to replace a live wallpaper graphics process: $RUNNING_WALLPAPER_PROCESSES" >&2
  echo "Quit Keira normally, wait for its Scene renderer to exit, then run this command again." >&2
  exit 1
fi

# A compile/package validation must never mutate the bundle backing a running
# app or extension. Put that build beside it and leave the live graphics stack
# completely untouched.
if [[ "$MODE" == "--build-only" && ( -n "$RUNNING_WALLPAPER_PROCESSES" || "$STAGED_BUILD" == true ) ]]; then
  APP_BUNDLE="$DIST_DIR/$APP_NAME-staged.app"
else
  APP_BUNDLE="$DIST_DIR/Keira.app"
fi
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_MACOS="$APP_CONTENTS/MacOS"
APP_RESOURCES="$APP_CONTENTS/Resources"
APP_HELPERS="$APP_CONTENTS/Helpers"
APP_BINARY="$APP_MACOS/$APP_NAME"
INFO_PLIST="$APP_CONTENTS/Info.plist"
if [[ "$STAGED_BUILD" == true ]]; then
  PROVIDER_HOST_BUNDLE="$DIST_DIR/KeiraWallpaperProvider-staged.app"
else
  PROVIDER_HOST_BUNDLE="$DIST_DIR/KeiraWallpaperProvider.app"
fi
PROVIDER_HOST_CONTENTS="$PROVIDER_HOST_BUNDLE/Contents"
PROVIDER_HOST_MACOS="$PROVIDER_HOST_CONTENTS/MacOS"
PROVIDER_HOST_EXTENSIONS="$PROVIDER_HOST_CONTENTS/Extensions"
PROVIDER_HOST_BINARY="$PROVIDER_HOST_MACOS/KeiraWallpaperProvider"
PROVIDER_HOST_PLIST="$PROVIDER_HOST_CONTENTS/Info.plist"
PROVIDER_EXTENSION="$PROVIDER_HOST_EXTENSIONS/KeiraWallpaperExtension.appex"

if [[ -z "${DEVELOPER_DIR:-}" && "$(/usr/bin/xcode-select -p)" == "/Library/Developer/CommandLineTools" ]]; then
  if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
  elif [[ -d "/Applications/Xcode-beta.app/Contents/Developer" ]]; then
    export DEVELOPER_DIR="/Applications/Xcode-beta.app/Contents/Developer"
  fi
fi

cd "$ROOT_DIR"
# SwiftPM's Swift Build backend can stamp the deployment target as the linked
# SDK version. AppKit then selects legacy chrome even on modern macOS. Record
# the SDK actually used to compile, independently of our macOS 26 minimum.
MACOS_SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SWIFT_BUILD_ARGUMENTS=(
  -c "$CONFIGURATION"
  -Xlinker -platform_version -Xlinker macos
  -Xlinker "$MIN_SYSTEM_VERSION" -Xlinker "$MACOS_SDK_VERSION"
)
if [[ -n "${KEIRA_SPARKLE_PUBLIC_KEY:-}" ]]; then
  [[ "$KEIRA_SPARKLE_PUBLIC_KEY" =~ ^[a-zA-Z0-9+/]{43}=$ ]] || { echo 'Invalid Sparkle public key' >&2; exit 2; }
  SPARKLE_ROOT="$("$ROOT_DIR/script/lib/prepare_sparkle.sh")"
  SWIFT_BUILD_ARGUMENTS+=(
    -Xswiftc -DKEIRA_SPARKLE -Xswiftc -F -Xswiftc "$SPARKLE_ROOT"
    -Xlinker -F -Xlinker "$SPARKLE_ROOT" -Xlinker -rpath -Xlinker '@executable_path/../Frameworks'
  )
fi
swift build "${SWIFT_BUILD_ARGUMENTS[@]}"
BUILD_DIR="$(swift build "${SWIFT_BUILD_ARGUMENTS[@]}" --show-bin-path)"
BUILD_BINARY="$BUILD_DIR/Keira"

# A configured development checkout can keep its compatibility renderer
# while the MIT provider is validated separately. Both speak protocol v1.
source "$ROOT_DIR/script/lib/renderer_selection.sh"
select_keira_renderer "$ROOT_DIR"
SCENE_CONFIGURATION="Debug"
if [[ "$CONFIGURATION" == "release" || "${KEIRA_OPTIMIZE_LIVE_RENDERER:-0}" == 1 ]]; then
  SCENE_CONFIGURATION="Release"
fi
"$ROOT_DIR/script/lib/build_scene_renderer.sh" build --configuration "$SCENE_CONFIGURATION" --jobs 4
renderer_name=KeiraSceneRenderer
# The separately maintained compatibility build still emits its original filenames.
if [[ "$RENDERER_MODE" == compatibility ]]; then renderer_name=KEIRASceneRenderer; fi
SCENE_RENDERER_BUNDLE="$RENDERER_BUILD_ROOT/$SCENE_CONFIGURATION/output/$renderer_name.app"
if [[ ! -x "$SCENE_RENDERER_BUNDLE/Contents/MacOS/$renderer_name" ]]; then
  echo "Scene renderer build did not produce $SCENE_RENDERER_BUNDLE" >&2
  exit 1
fi

rm -rf "$APP_BUNDLE" "$PROVIDER_HOST_BUNDLE"
mkdir -p "$APP_MACOS" "$APP_RESOURCES" "$APP_HELPERS"
NOW_PLAYING_ROOT="$("$ROOT_DIR/script/lib/prepare_now_playing.sh")"
mkdir -p "$APP_CONTENTS/Frameworks" "$APP_RESOURCES/Licenses"
ditto "$NOW_PLAYING_ROOT/MediaRemoteAdapter.framework" "$APP_CONTENTS/Frameworks/MediaRemoteAdapter.framework"
cp "$NOW_PLAYING_ROOT/mediaremote-adapter.pl" "$APP_RESOURCES/"
cp "$NOW_PLAYING_ROOT/LICENSE" "$APP_RESOURCES/Licenses/MediaRemoteAdapter-BSD-3-Clause.txt"
cp "$BUILD_BINARY" "$APP_BINARY"
chmod 644 "$APP_RESOURCES/mediaremote-adapter.pl" "$APP_CONTENTS/Frameworks/MediaRemoteAdapter.framework/Resources/Info.plist"
cp "$ROOT_DIR/LICENSE" "$APP_RESOURCES/Licenses/Keira-MIT.txt"
cp "$ROOT_DIR/.build/checkouts/zstd/LICENSE" "$APP_RESOURCES/Licenses/Zstandard-BSD.txt"
"$ROOT_DIR/script/lib/build_intent_metadata.sh" "$APP_RESOURCES" "$CONFIGURATION"
chmod +x "$APP_BINARY"
/usr/bin/ditto "$SCENE_RENDERER_BUNDLE" "$APP_HELPERS/KeiraSceneRenderer.app"
renderer_contents="$APP_HELPERS/KeiraSceneRenderer.app/Contents"
renderer_plist="$renderer_contents/Info.plist"
if [[ "$RENDERER_MODE" == compatibility ]]; then
  # Only normalize the staged copy. Keep the original notices and protocol marker.
  mv "$renderer_contents/MacOS/$renderer_name" "$renderer_contents/MacOS/KeiraSceneRenderer"
  mv "$renderer_contents/Resources/$renderer_name.json" "$renderer_contents/Resources/KeiraSceneRenderer.json"
  mv "$renderer_contents/Resources/KEIRASceneProviderProtocolVersion" "$renderer_contents/Resources/KeiraSceneProviderProtocolVersion"
  plutil -replace CFBundleExecutable -string KeiraSceneRenderer "$renderer_plist"
fi
for name_key in CFBundleName CFBundleDisplayName; do
  /usr/bin/plutil -replace "$name_key" -string "Keira Scene Renderer" "$renderer_plist"
done
/bin/rm -rf \
  "$renderer_contents/MacOS/$renderer_name.d" \
  "$renderer_contents/MacOS/$renderer_name.dSYM" \
  "$renderer_contents/MacOS/$renderer_name.emit-module.d"

ditto "$BUILD_DIR/Keira_Keira.bundle" "$APP_RESOURCES/Keira_Keira.bundle"
RESOURCE_BUNDLE_PLIST="$APP_RESOURCES/Keira_Keira.bundle/Contents/Info.plist"
if [[ -f "$RESOURCE_BUNDLE_PLIST" ]]; then
  /usr/bin/plutil -replace CFBundleIdentifier \
    -string "$BUNDLE_ID.resources" \
    "$RESOURCE_BUNDLE_PLIST"
fi
ICON_SOURCE="$ROOT_DIR/Sources/Keira/Resources/Keira.icon"
if [[ -d "$ICON_SOURCE" ]] && xcrun --find actool >/dev/null 2>&1; then
  # Compile the Icon Composer source so macOS receives native Aqua, Dark Aqua,
  # tintable, and layered renditions in Assets.car plus an .icns fallback.
  xcrun actool \
    --compile "$APP_RESOURCES" \
    --platform macosx \
    --minimum-deployment-target "$MIN_SYSTEM_VERSION" \
    --app-icon Keira \
    --output-partial-info-plist "$APP_RESOURCES/.Keira-Icon-Info.plist" \
    "$ICON_SOURCE" >/dev/null
  rm -f "$APP_RESOURCES/.Keira-Icon-Info.plist"
else
  echo "warning: actool is unavailable; using the checked-in static Keira.icns fallback" >&2
  cp "$ROOT_DIR/Sources/Keira/Resources/Keira.icns" "$APP_RESOURCES/Keira.icns"
fi
"$ROOT_DIR/ScreenSaver/script/build.sh"
cp -R "$ROOT_DIR/ScreenSaver/dist/Keira.saver" "$APP_RESOURCES/Keira.saver"

# The Apple-private native wallpaper extension is a macOS 26+ enhancement.
# Source builds on older systems or machines without full Xcode keep the public
# system-image + Keira.saver fallback instead of failing the whole app build.
OS_MAJOR="$(/usr/bin/sw_vers -productVersion | /usr/bin/awk -F. '{print $1}')"
if (( OS_MAJOR >= 26 )); then
  if /usr/bin/xcrun --find xcodebuild >/dev/null 2>&1; then
    EXTENSION_CONFIGURATION="Debug"
    if [[ "$CONFIGURATION" == "release" ]]; then EXTENSION_CONFIGURATION="Release"; fi
    "$ROOT_DIR/NativeWallpaperExtension/script/build.sh" "$EXTENSION_CONFIGURATION"
    mkdir -p "$PROVIDER_HOST_MACOS" "$PROVIDER_HOST_EXTENSIONS"
    xcrun clang \
      -arch arm64 \
      -arch x86_64 \
      -mmacosx-version-min=26.0 \
      -framework CoreFoundation \
      "$ROOT_DIR/NativeWallpaperExtension/ProviderHost/main.c" \
      -o "$PROVIDER_HOST_BINARY"
    cp "$ROOT_DIR/NativeWallpaperExtension/ProviderHost/Info.plist" "$PROVIDER_HOST_PLIST"
    cp -R \
      "$ROOT_DIR/NativeWallpaperExtension/dist/KeiraWallpaperExtension.appex" \
      "$PROVIDER_EXTENSION"
    plutil -replace CFBundleName -string "Keira Wallpaper Extension" "$PROVIDER_EXTENSION/Contents/Info.plist"
  else
    echo "warning: full Xcode is unavailable; native macOS 26 Lock Screen integration was not built" >&2
  fi
fi

cp "$ROOT_DIR/script/lib/Keira-Info.plist" "$INFO_PLIST"

CODESIGN_ARGUMENTS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$CONFIGURATION" == "release" ]]; then
  # Only Debug builds include the mobile listener and its Bonjour advertisement.
  plutil -remove NSBonjourServices "$INFO_PLIST"
  plutil -remove NSLocalNetworkUsageDescription "$INFO_PLIST"
  CODESIGN_ARGUMENTS+=(--options runtime)
fi

EXTENSION_ENTITLEMENTS="$ROOT_DIR/NativeWallpaperExtension/KeiraWallpaperExtension.entitlements"
APP_ENTITLEMENTS=""
GENERATED_EXTENSION_ENTITLEMENTS=""
GENERATED_APP_ENTITLEMENTS=""
if [[ "$SIGNING_IDENTITY" == "Apple Development:"* ]]; then
  GENERATED_EXTENSION_ENTITLEMENTS=$(
    /usr/bin/mktemp "${TMPDIR:-/tmp}/keira-extension-entitlements.XXXXXX"
  )
  /bin/cp "$EXTENSION_ENTITLEMENTS" "$GENERATED_EXTENSION_ENTITLEMENTS"
  /usr/libexec/PlistBuddy \
    -c 'Add :com.apple.security.get-task-allow bool true' \
    "$GENERATED_EXTENSION_ENTITLEMENTS"
  EXTENSION_ENTITLEMENTS="$GENERATED_EXTENSION_ENTITLEMENTS"

  GENERATED_APP_ENTITLEMENTS=$(
    /usr/bin/mktemp "${TMPDIR:-/tmp}/keira-app-entitlements.XXXXXX"
  )
  /usr/bin/plutil -create xml1 "$GENERATED_APP_ENTITLEMENTS"
  /usr/libexec/PlistBuddy \
    -c 'Add :com.apple.security.get-task-allow bool true' \
    "$GENERATED_APP_ENTITLEMENTS"
  APP_ENTITLEMENTS="$GENERATED_APP_ENTITLEMENTS"
fi
cleanup_signing_entitlements() {
  [[ -z "$GENERATED_EXTENSION_ENTITLEMENTS" ]] || \
    /bin/rm -f "$GENERATED_EXTENSION_ENTITLEMENTS"
  [[ -z "$GENERATED_APP_ENTITLEMENTS" ]] || \
    /bin/rm -f "$GENERATED_APP_ENTITLEMENTS"
}
trap cleanup_signing_entitlements EXIT
# Apple Development signatures are local, short-lived credentials and do not
# reliably receive a secure timestamp (notably with beta Xcode toolchains).
# Distribution identities still require one for Gatekeeper/notarization.
if [[ "$SIGNING_IDENTITY" != "-" && "$SIGNING_IDENTITY" != "Apple Development:"* ]]; then
  CODESIGN_ARGUMENTS+=(--timestamp)
elif [[ "$SIGNING_IDENTITY" == "-" ]]; then
  echo "warning: using ad-hoc signing for a local build; set KEIRA_SIGNING_IDENTITY for release distribution" >&2
fi

# Sign nested code first, then seal the containing app. This ordering is
# required for a production Developer ID signature to remain valid.
APP_CODESIGN_ARGUMENTS=("${CODESIGN_ARGUMENTS[@]}")
if [[ -n "$APP_ENTITLEMENTS" ]]; then
  APP_CODESIGN_ARGUMENTS+=(--entitlements "$APP_ENTITLEMENTS")
fi
if [[ -n "${KEIRA_RELEASE_VERSION:-}" ]]; then
  [[ -d "$PROVIDER_EXTENSION" ]] || { echo "Distribution builds require the macOS 26 wallpaper provider." >&2; exit 1; }
  for plist in "$INFO_PLIST" "$PROVIDER_HOST_PLIST" "$PROVIDER_EXTENSION/Contents/Info.plist"; do
    plutil -replace CFBundleShortVersionString -string "$KEIRA_RELEASE_VERSION" "$plist"
    plutil -replace CFBundleVersion -string "${KEIRA_RELEASE_BUILD:?}" "$plist"
  done
fi
if [[ -n "${KEIRA_SPARKLE_PUBLIC_KEY:-}" ]]; then
  framework="$APP_CONTENTS/Frameworks/Sparkle.framework"
  mkdir -p "$APP_CONTENTS/Frameworks"
  ditto "$SPARKLE_ROOT/Sparkle.framework" "$framework"
  cp "$SPARKLE_ROOT/LICENSE" "$APP_RESOURCES/Sparkle-LICENSE"
  plutil -insert SUPublicEDKey -string "$KEIRA_SPARKLE_PUBLIC_KEY" "$INFO_PLIST"
  plutil -insert SUFeedURL -string 'https://github.com/declanhuggins/keira/releases/latest/download/appcast.xml' "$INFO_PLIST"
  plutil -insert SURequireSignedFeed -bool true "$INFO_PLIST"
  for inner in XPCServices/Downloader.xpc XPCServices/Installer.xpc Updater.app Autoupdate; do
    /usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" --preserve-metadata=entitlements "$framework/Versions/B/$inner"
  done
  /usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" "$framework"
fi
/usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" "$APP_CONTENTS/Frameworks/MediaRemoteAdapter.framework"
/usr/bin/codesign --verify --strict "$APP_CONTENTS/Frameworks/MediaRemoteAdapter.framework"
/usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" "$APP_RESOURCES/Keira.saver"
RENDERER_SIGNING=("${CODESIGN_ARGUMENTS[@]}")
if [[ "$RENDERER_MODE" == compatibility ]]; then
  RENDERER_SIGNING+=(--entitlements "$COMPATIBILITY_ROOT/SceneRenderer/src/MacApp/KEIRASceneRenderer.entitlements")
fi
/usr/bin/codesign "${RENDERER_SIGNING[@]}" "$APP_HELPERS/KeiraSceneRenderer.app"
if [[ -d "$PROVIDER_EXTENSION" ]]; then
  /usr/bin/codesign "${CODESIGN_ARGUMENTS[@]}" \
    --entitlements "$EXTENSION_ENTITLEMENTS" \
    "$PROVIDER_EXTENSION"
  /usr/bin/codesign --verify --strict "$PROVIDER_EXTENSION"
  /usr/bin/codesign "${APP_CODESIGN_ARGUMENTS[@]}" "$PROVIDER_HOST_BUNDLE"
  /usr/bin/codesign --verify --deep --strict "$PROVIDER_HOST_BUNDLE"
fi
/usr/bin/codesign "${APP_CODESIGN_ARGUMENTS[@]}" "$APP_BUNDLE"
/usr/bin/codesign --verify --deep --strict "$APP_BUNDLE"
"$ROOT_DIR/script/Tests/BundledSceneRendererTests.sh" "$APP_BUNDLE" "$RENDERER_MODE"
"$ROOT_DIR/script/Tests/NativeWallpaperPackagingTests.sh" "$APP_BUNDLE" "$PROVIDER_HOST_BUNDLE"
"$ROOT_DIR/script/Tests/BundleIdentityTests.sh" "$APP_BUNDLE" "$PROVIDER_HOST_BUNDLE" "$CONFIGURATION"

ensure_no_live_wallpaper_processes() {
  local running_processes
  running_processes="$(live_wallpaper_processes)"
  if [[ -n "$running_processes" ]]; then
    echo "Refusing to replace a live wallpaper graphics process: $running_processes" >&2
    echo "Quit Keira normally, wait for its Scene renderer to exit, then run this command again." >&2
    exit 1
  fi
}

open_app() {
  ensure_no_live_wallpaper_processes
  /usr/bin/open "$APP_BUNDLE"
}

case "$MODE" in
  run)
    open_app
    ;;
  --debug|debug)
    ensure_no_live_wallpaper_processes
    lldb -- "$APP_BINARY"
    ;;
  --logs|logs)
    open_app
    /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\""
    ;;
  --telemetry|telemetry)
    open_app
    /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\""
    ;;
  --verify|verify)
    open_app
    sleep 2
    pgrep -x "$APP_NAME" >/dev/null
    ;;
  --build-only)
    ;;
  *)
    echo "usage: $0 [run|--build-only|--debug|--logs|--telemetry|--verify] [--configuration debug|release|--release] [--staged]" >&2
    exit 2
    ;;
esac
