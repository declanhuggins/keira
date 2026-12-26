#!/usr/bin/env bash

set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repository_root="$(cd "$script_directory/.." && pwd -P)"
mode="fast"

if (( $# > 1 )); then
  echo "usage: $0 [--full]" >&2
  exit 64
fi
if (( $# == 1 )); then
  [[ "$1" == "--full" ]] || {
    echo "usage: $0 [--full]" >&2
    exit 64
  }
  mode="full"
fi

cd "$repository_root"

printf '%s\n' '==> Validating Scene renderer source'
./script/build_scene_renderer.sh prepare

printf '%s\n' '==> Running Swift tests'
swift test

printf '%s\n' '==> Running desktop companion tests'
npm test --prefix Companion

printf '%s\n' '==> Running portable iOS core tests'
swift test --package-path iOS

if [[ "$mode" == "full" ]]; then
  printf '%s\n' '==> Running native wallpaper geometry tests'
  ./NativeWallpaperExtension/script/test_geometry.sh

  printf '%s\n' '==> Running native wallpaper startup tests'
  ./NativeWallpaperExtension/script/test_startup.sh

  printf '%s\n' '==> Running native video playback regression tests'
  ./NativeWallpaperExtension/script/test_video_renderer.sh

  printf '%s\n' '==> Running Scene renderer tests'
  # Hosted macOS VMs can lack a Metal device. Keep compilation and all
  # hardware-independent tests on those runners. Local full checks stay strict.
  metal=available
  if [[ "${GITHUB_ACTIONS:-}" == true && "${KEIRA_RENDERER:-}" == mit ]]; then
    metal=$(swift -e 'import Metal; print(MTLCreateSystemDefaultDevice() == nil ? "absent" : "available")')
  fi
  if [[ "$metal" == absent ]]; then
    echo "::warning::No Metal device on this runner. Verify GPU playback and export on a physical Mac before release."
    swift test --package-path KeiraRenderer
  else
    ./script/build_scene_renderer.sh test --configuration Debug
  fi
  source ./script/renderer_selection.sh
  select_keira_renderer "$repository_root"
  if [[ "$RENDERER_MODE" == compatibility ]]; then
    KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug
  fi

  python3 -m unittest script/Tests/test_export_scene_render.py

  printf '%s\n' '==> Building and validating the application bundle'
  ./script/build_and_run.sh --build-only

  printf '%s\n' '==> Building the iOS application and test bundle'
  ./script/build_ios.sh --skip-core-tests
fi

printf 'Keira %s checks passed.\n' "$mode"
