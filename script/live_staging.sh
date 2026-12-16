#!/usr/bin/env bash
# SPDX-License-Identifier: MIT

# This lock is per user because different checkouts share /Applications.
# Descriptor 9 belongs to the updater. Closing it releases the lock, including
# on failure, without unlinking another update's lock file.
lock_keira_live_update() {
  local cache_root="$1"
  /bin/mkdir -p "$cache_root" || return 1
  exec 9>>"$cache_root/keira-live-update.lock" || return 1
  /usr/bin/lockf -s -t 0 9
}

new_keira_stage() {
  local dist="$1"
  /bin/mkdir -p "$dist" || return 1
  /usr/bin/mktemp -d "$dist/.keira-live.XXXXXXXX"
}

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

verify_keira_stage() {
  local bundle="$1" executable="$2"
  [[ -d "$bundle" && ! -L "$bundle" && -f "$bundle/Contents/Info.plist" &&
     -x "$bundle/Contents/MacOS/$executable" ]] || return 1
  /usr/bin/codesign --verify --deep --strict "$bundle"
}

# A case-only rename must never merge or relocate a store. On case-sensitive
# volumes keep the original directory, including absolute paths saved in it.
normalize_keira_directory() {
  /usr/bin/python3 - "$1" <<'PY'
import os, sys
parent = sys.argv[1]
old = os.path.join(parent, "KEIRA")
new = os.path.join(parent, "Keira")
if os.path.islink(old) or os.path.islink(new):
    sys.exit("Refusing a linked Keira directory")
if os.path.isdir(old) and os.path.exists(new):
    if not os.path.samefile(old, new):
        sys.exit("Found two separate Keira directories")
    if "KEIRA" in os.listdir(parent):
        os.rename(old, new)
PY
}
