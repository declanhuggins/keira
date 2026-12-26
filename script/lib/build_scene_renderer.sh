#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$root"
source "$root/script/lib/renderer_selection.sh"
select_keira_renderer "$root"
# The optional static rasterizer is built outside the source package.
# Direct SwiftPM and Core Text-only builds remain usable offline.
font_root=""
if [[ "${1:-build}" != prepare && "${1:-build}" != --help && "${1:-build}" != -h &&
      "${KEIRA_SCENE_FONTS:-freetype}" == freetype ]]; then
  font_root="$("$root/script/lib/prepare_scene_fonts.sh")"
fi
export KEIRA_FONT_ROOT="$font_root"
export KEIRA_FONT_BRIDGE="$root/KeiraRenderer/Sources/SceneFontRaster"
if [[ "$RENDERER_MODE" == compatibility ]]; then
  exec "$COMPATIBILITY_ROOT/script/build_scene_renderer.sh" "$@"
fi
mode="${1:-build}"
if [[ "$mode" == --help || "$mode" == -h ]]; then
  echo 'build_scene_renderer.sh [prepare|build|test] [--configuration Debug|Release] [--build-root PATH] [--jobs N]'
  exit 0
fi
if [[ "$mode" != -* ]]; then
  if (( $# )); then shift; fi
else mode=build; fi
case "$mode" in prepare|test|build) ;; *) echo "Unknown renderer action" >&2; exit 2;; esac
configuration=Release
jobs=4
while (( $# )); do
  case "$1" in
    --configuration) configuration="$2" ;;
    --jobs) jobs="$2" ;;
    --build-root) RENDERER_BUILD_ROOT="$2" ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift 2
done
case "$configuration" in Debug) flavor=debug ;; Release) flavor=release ;; *) exit 2;; esac
[[ "$jobs" =~ ^[1-9][0-9]*$ ]] || exit 2
for file in LICENSE KeiraRenderer/{Package.swift,Info.plist,KeiraRenderer.json}; do
  [[ -f "$file" && ! -L "$file" ]] || { echo "Missing renderer input: $file" >&2; exit 1; }
done
[[ "$mode" != prepare ]] || { echo 'Keira MIT renderer sources present.'; exit 0; }
target="$RENDERER_BUILD_ROOT/$configuration"
options=(--package-path "$root/KeiraRenderer" --scratch-path "$RENDERER_BUILD_ROOT/swift" -c "$flavor" --jobs "$jobs")
if [[ -n "$font_root" ]]; then
  options+=(-Xswiftc -DKEIRA_FREETYPE -Xcc -DKEIRA_FREETYPE -Xcc "-I$font_root/include" -Xlinker "$font_root/libfreetype.a")
fi
if [[ "$mode" == test ]]; then swift test "${options[@]}"; fi
swift build "${options[@]}" --product KeiraSceneProvider
binary="$(swift build "${options[@]}" --show-bin-path)/KeiraSceneProvider"
mkdir -p "$target/output"
stage=$(mktemp -d "$target/output/.stage.XXXXXXXX")
app="$stage/KeiraSceneRenderer.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Licenses"
cp "$binary" "$app/Contents/MacOS/KeiraSceneRenderer"
cp KeiraRenderer/Info.plist "$app/Contents/"
cp KeiraRenderer/KeiraRenderer.json "$app/Contents/Resources/KeiraSceneRenderer.json"
cp script/lib/KeiraSceneProviderProtocolVersion "$app/Contents/Resources/KeiraSceneProviderProtocolVersion"
cp LICENSE "$app/Contents/Resources/Licenses/Keira-MIT.txt"
if [[ -n "$font_root" ]]; then
  cp "$font_root/FreeType-LICENSE.txt" "$app/Contents/Resources/Licenses/"
fi
codesign --force --sign - "$app"
codesign --verify --strict "$app"
if [[ "$mode" == test ]]; then
  python3 script/Tests/check_render_provider.py "$app"
fi
# Install the artifact only in our build directory, never into the live app.
if [[ -e "$target/output/KeiraSceneRenderer.app" ]]; then
  mv "$target/output/KeiraSceneRenderer.app" "$stage/previous.app"
fi
mv "$app" "$target/output/"
if [[ -d "$stage/previous.app" ]]; then
  /usr/bin/python3 -c 'import shutil,sys; shutil.rmtree(sys.argv[1])' "$stage/previous.app"
fi
rmdir "$stage"
