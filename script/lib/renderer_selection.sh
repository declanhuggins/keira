#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Only local Git configuration or an explicit environment override can select
# an external provider. Never discover code in neighboring workspaces.
select_keira_renderer() {
  local checkout="$1" selected
  selected="${KEIRA_RENDERER:-}"
  COMPATIBILITY_ROOT=""
  if [[ -z "$selected" || "$selected" == compatibility ]]; then
    COMPATIBILITY_ROOT="$(git -C "$checkout" config --local --get keira.compatibilityRoot 2>/dev/null || true)"
    [[ -z "$COMPATIBILITY_ROOT" ]] || selected=compatibility
  fi
  RENDERER_MODE="${selected:-mit}"
  case "$RENDERER_MODE" in
    mit)
      RENDERER_BUILD_ROOT="$checkout/.build/keira-renderer"
      ;;
    compatibility)
      if [[ "$COMPATIBILITY_ROOT" != /* || ! -d "$COMPATIBILITY_ROOT/SceneRenderer" ||
            ! -x "$COMPATIBILITY_ROOT/script/build_scene_renderer.sh" ]]; then
        echo "The configured compatibility source is unavailable. Check keira.compatibilityRoot." >&2
        return 1
      fi
      if [[ -n "${KEIRA_RELEASE_VERSION:-}" ]]; then
        echo "The external compatibility renderer is excluded from Keira releases." >&2
        return 1
      fi
      RENDERER_BUILD_ROOT="$COMPATIBILITY_ROOT/.build/scene-renderer-standalone"
      ;;
    *) echo "Choose KEIRA_RENDERER=mit or compatibility." >&2; return 2 ;;
  esac
}
