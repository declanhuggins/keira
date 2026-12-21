#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-build}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCES_DIR="$ROOT_DIR/Sources"
RESOURCES_DIR="$ROOT_DIR/Resources"
TESTS_DIR="$ROOT_DIR/Tests"
BUILD_DIR="$ROOT_DIR/.build"
DIST_DIR="$ROOT_DIR/dist"
BUNDLE_NAME="Keira.saver"
BUNDLE="$DIST_DIR/$BUNDLE_NAME"
EXECUTABLE="$BUNDLE/Contents/MacOS/KeiraScreenSaver"
MIN_VERSION="14.0"

case "$MODE" in
  build|--install|--test-only) ;;
  *)
    echo "usage: $0 [build|--test-only|--install]" >&2
    exit 2
    ;;
esac

mkdir -p "$BUILD_DIR" "$DIST_DIR"

COMMON_FLAGS=(
  -fobjc-arc
  -fmodules
  -Wall
  -Wextra
  -Werror
  -Wno-deprecated-declarations
  -mmacosx-version-min="$MIN_VERSION"
  -I "$SOURCES_DIR"
)

clang "${COMMON_FLAGS[@]}" \
  "$SOURCES_DIR/KeiraScreenSaverHandoff.m" \
  "$SOURCES_DIR/KeiraScreenSaverMediaValidation.m" \
  "$TESTS_DIR/HandoffTests.m" \
  -framework AVFoundation \
  -framework Foundation \
  -framework ImageIO \
  -o "$BUILD_DIR/HandoffTests"
"$BUILD_DIR/HandoffTests"
if [[ "$MODE" == "--test-only" ]]; then
  exit 0
fi

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"

ARCH_FLAGS=()
IFS=' ' read -r -a ARCHITECTURES <<< "${KEIRA_SAVER_ARCHS:-arm64 x86_64}"
for architecture in "${ARCHITECTURES[@]}"; do
  ARCH_FLAGS+=( -arch "$architecture" )
done

clang "${COMMON_FLAGS[@]}" "${ARCH_FLAGS[@]}" \
  -bundle \
  "$SOURCES_DIR/KeiraScreenSaverHandoff.m" \
  "$SOURCES_DIR/KeiraScreenSaverMediaValidation.m" \
  "$SOURCES_DIR/KeiraScreenSaverView.m" \
  -framework AppKit \
  -framework AVFoundation \
  -framework Foundation \
  -framework ImageIO \
  -framework QuartzCore \
  -framework ScreenSaver \
  -o "$EXECUTABLE"

cp "$RESOURCES_DIR/Info.plist" "$BUNDLE/Contents/Info.plist"

/usr/bin/plutil -lint "$BUNDLE/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$BUNDLE"
/usr/bin/codesign --verify --strict "$BUNDLE"

clang "${COMMON_FLAGS[@]}" \
  "$TESTS_DIR/BundleLoadTests.m" \
  -framework AppKit \
  -framework Foundation \
  -framework ScreenSaver \
  -o "$BUILD_DIR/BundleLoadTests"
"$BUILD_DIR/BundleLoadTests" "$BUNDLE"

echo "Built $BUNDLE"
echo "Architectures: $(/usr/bin/lipo -archs "$EXECUTABLE")"

if [[ "$MODE" == "--install" ]]; then
  INSTALL_DIR="$HOME/Library/Screen Savers"
  NEW_BUNDLE="$INSTALL_DIR/$BUNDLE_NAME"
  LEGACY_BUNDLE="$INSTALL_DIR/KEIRA.saver"
  if [[ -L "$INSTALL_DIR" || -L "$NEW_BUNDLE" || -L "$LEGACY_BUNDLE" ]]; then
    echo "Refusing a linked screen saver destination." >&2
    exit 1
  fi
  # Keep a distinct path that macOS may have selected on a case-sensitive volume.
  if [[ -d "$LEGACY_BUNDLE" && ! -e "$NEW_BUNDLE" ]]; then
    NEW_BUNDLE="$LEGACY_BUNDLE"
  elif [[ -e "$LEGACY_BUNDLE" && ! "$LEGACY_BUNDLE" -ef "$NEW_BUNDLE" ]]; then
    echo "Found two separate Keira screen savers. Leaving both intact." >&2
    exit 1
  fi
  if [[ -e "$NEW_BUNDLE" ]] &&
      [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$NEW_BUNDLE/Contents/Info.plist")" != com.keiraengine.keira.screensaver ]]; then
    echo "Refusing to replace an unrecognized screen saver." >&2
    exit 1
  fi
  mkdir -p "$INSTALL_DIR"
  STAGE="$(mktemp -d "$INSTALL_DIR/.Keira.XXXXXXXX")"
  trap 'if [[ ! -e "$STAGE/previous" ]]; then rm -rf "$STAGE"; fi' EXIT
  cp -R "$BUNDLE" "$STAGE/new"
  if [[ -e "$NEW_BUNDLE" ]]; then mv "$NEW_BUNDLE" "$STAGE/previous"; fi
  if ! mv "$STAGE/new" "$NEW_BUNDLE"; then
    if [[ -e "$STAGE/previous" ]]; then mv "$STAGE/previous" "$NEW_BUNDLE"; fi
    exit 1
  fi
  rm -rf "$STAGE/previous"
  echo "Installed $NEW_BUNDLE"
fi
