#!/usr/bin/env bash

set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repository_root="$(cd "$script_directory/.." && pwd -P)"
dist_directory="$repository_root/dist"
active_bundle="/Applications/Keira.app"
previous_bundle="$dist_directory/Keira-previous.app"
previous_archive="$dist_directory/Keira-previous.zip"
failed_bundle="$dist_directory/Keira-failed.app"
provider_bundle="$HOME/Library/Application Support/Keira/KeiraWallpaperProvider.app"
legacy_provider_bundle="/Applications/KEIRAWallpaperProvider.app"
previous_provider_bundle="$dist_directory/KeiraWallpaperProvider-previous.app"
pending_provider_bundle="$dist_directory/KeiraWallpaperProvider-pending.app"
native_recovery_marker="$HOME/Library/Application Support/Keira/native-provider-update-recovery-pending"
configuration="debug"
optimize_renderer=1
restart_provider=false

usage() {
  cat <<'USAGE'
Build, safely replace, and relaunch the local live Keira app.

Usage:
  update_live.sh [--configuration debug|release|--release] [--restart-provider]

The default update pairs the development host with an optimized Scene renderer.
Use --configuration debug to debug the renderer itself.

The visible Keira app and its wallpaper provider have separate update
lifecycles. Ordinary UI updates replace /Applications/Keira.app without
touching the provider in Application Support. WallpaperAgent keeps the
same signed provider container and live process. By default, provider changes
wait for a later run when the provider is dormant. With --restart-provider,
a changed or relocating provider receives a termination request after staging succeeds.
This may briefly interrupt the wallpaper. A still-active provider is never replaced.
USAGE
}

fail() {
  printf 'Keira live update: %s\n' "$*" >&2
  exit 1
}

while (( $# > 0 )); do
  case "$1" in
    --configuration)
      shift
      (( $# > 0 )) || fail "--configuration requires debug or release"
      [[ "$1" == "debug" || "$1" == "release" ]] ||
        fail "--configuration requires debug or release"
      configuration="$1"
      optimize_renderer=0
      ;;
    --restart-provider)
      restart_provider=true
      ;;
    --release)
      configuration="release"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      usage >&2
      exit 64
      ;;
  esac
  shift
done

live_host_processes() {
  local process_name
  for process_name in Keira KEIRA KeiraSceneRenderer KEIRASceneRenderer; do
    if /usr/bin/pgrep -x "$process_name" >/dev/null 2>&1; then
      printf '%s\n' "$process_name"
    fi
  done
}

wait_for_host_stack_to_exit() {
  local attempt
  for (( attempt = 0; attempt < 80; attempt += 1 )); do
    [[ -z "$(live_host_processes)" ]] && return 0
    sleep 0.25
  done
  return 1
}

wait_for_keira_to_launch() {
  # An app that aborts during initialization can still appear in pgrep.
  local attempt pid previous_pid="" stable=0
  for (( attempt = 0; attempt < 60; attempt += 1 )); do
    pid="$(/usr/bin/pgrep -nx Keira || true)"
    if [[ -n "$pid" && "$(/bin/ps -p "$pid" -o comm= || true)" == "$active_bundle/Contents/MacOS/Keira" ]]; then
      if [[ "$pid" != "$previous_pid" ]]; then stable=0; fi
      previous_pid="$pid"
      stable=$((stable + 1))
      if (( stable >= 13 )); then return 0; fi
    else
      stable=0
    fi
    sleep 0.25
  done
  return 1
}

request_normal_quit() {
  if /usr/bin/pgrep -x '(KEIRA|Keira)' >/dev/null 2>&1; then
    /usr/bin/osascript -e 'tell application id "com.keiraengine.keira" to quit' || return 1
  fi
}

extension_in_bundle() {
  local name=KeiraWallpaperExtension
  if [[ "$1" == "$legacy_provider_bundle" ]]; then name=KEIRAWallpaperExtension; fi
  printf '%s\n' "$1/Contents/Extensions/$name.appex"
}

provider_process_path() {
  local pid=$1
  /bin/ps -p "$pid" -ww -o comm= 2>/dev/null
}

provider_process_is_stable_pid() {
  local pid=$1
  local name=KeiraWallpaperExtension
  if [[ "$installed_provider_bundle" == "$legacy_provider_bundle" ]]; then
    name=KEIRAWallpaperExtension
  fi
  [[ "$(provider_process_path "$pid")" == "$installed_provider_bundle/Contents/Extensions/$name.appex/Contents/MacOS/$name" ]]
}

mark_native_provider_recovery_pending() {
  /bin/mkdir -p "$(/usr/bin/dirname "$native_recovery_marker")"
  /usr/bin/touch "$native_recovery_marker"
}

clear_native_provider_recovery_pending() {
  /bin/rm -f "$native_recovery_marker"
}

unsigned_extension_fingerprint() {
  local extension_path=$1
  local temporary_root unsigned_copy fingerprint
  temporary_root="$(/usr/bin/mktemp -d "$dist_directory/.provider-fingerprint.XXXXXX")"
  unsigned_copy="$temporary_root/KeiraWallpaperExtension.appex"
  /usr/bin/ditto "$extension_path" "$unsigned_copy"
  /usr/bin/codesign --remove-signature "$unsigned_copy" >/dev/null 2>&1 || {
    /bin/rm -rf "$temporary_root"
    return 1
  }
  fingerprint=$(
    cd "$unsigned_copy"
    /usr/bin/find . -type f \
      ! -path './Contents/_CodeSignature/*' \
      ! -name embedded.provisionprofile \
      -print |
      LC_ALL=C /usr/bin/sort |
      while IFS= read -r relative_path; do
        /usr/bin/printf '%s\0' "$relative_path"
        /usr/bin/shasum -a 256 "$relative_path" | /usr/bin/awk '{ print $1 }'
      done |
      /usr/bin/shasum -a 256 |
      /usr/bin/awk '{ print $1 }'
  )
  /bin/rm -rf "$temporary_root"
  [[ -n "$fingerprint" ]] || return 1
  printf '%s\n' "$fingerprint"
}

register_application() {
  local bundle=$1
  local lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
  "$lsregister" -f -R -trusted "$bundle"
}

register_provider_extension() {
  local extension_path
  extension_path="$(extension_in_bundle "$provider_bundle")"
  [[ -d "$extension_path" ]] || return 1
  /usr/bin/pluginkit -a "$extension_path"
  /usr/bin/pluginkit -e use -i com.keiraengine.keira.wallpaper-extension
}

registered_provider_paths() {
  /usr/bin/pluginkit -m -A -D -vv \
    -i com.keiraengine.keira.wallpaper-extension 2>/dev/null |
    /usr/bin/sed -n 's/^[[:space:]]*Path = //p'
}

provider_registration_is_canonical() {
  local canonical_path path path_count=0 canonical_count=0
  canonical_path="$(extension_in_bundle "$provider_bundle")"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    path_count=$((path_count + 1))
    [[ "$path" == "$canonical_path" ]] && canonical_count=$((canonical_count + 1))
  done < <(registered_provider_paths)
  [[ "$path_count" -eq 1 && "$canonical_count" -eq 1 ]]
}

repair_provider_registration() {
  local canonical_path path
  canonical_path="$(extension_in_bundle "$provider_bundle")"
  [[ -d "$canonical_path" ]] || return 1
  if provider_registration_is_canonical; then
    return 0
  fi
  while IFS= read -r path; do
    [[ -n "$path" && "$path" != "$canonical_path" ]] || continue
    /usr/bin/pluginkit -r "$path" >/dev/null 2>&1 || true
  done < <(registered_provider_paths)
  register_application "$provider_bundle" || return 1
  register_provider_extension || return 1
  provider_registration_is_canonical
}

archive_previous_host() {
  [[ -e "$previous_bundle" ]] || return 0
  local previous_identifier
  previous_identifier=$(
    /usr/bin/plutil -extract CFBundleIdentifier raw \
      "$previous_bundle/Contents/Info.plist" 2>/dev/null || true
  )
  if [[ "$previous_identifier" != "com.keiraengine.keira" ]]; then
    /bin/rm -rf "$previous_bundle"
    return 0
  fi
  /bin/rm -f "$previous_archive"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent \
    "$previous_bundle" "$previous_archive"
  /bin/rm -rf "$previous_bundle"
}

cd "$repository_root"
source "$script_directory/live_staging.sh"
lock_keira_live_update "$HOME/Library/Caches/com.keiraengine.keira" ||
  fail "cannot acquire the live update lock. Another update may be running."
source "$script_directory/renderer_selection.sh"
select_keira_renderer "$repository_root"
# Case-sensitive volumes can hold both spellings. Never overwrite a second install.
installed_host="$active_bundle"
legacy_host="/Applications/KEIRA.app"
if [[ -e "$legacy_host" ]]; then
  [[ ! -e "$active_bundle" || "$legacy_host" -ef "$active_bundle" ]] ||
    fail "both Keira.app and KEIRA.app exist; leaving both intact"
  installed_host="$legacy_host"
fi
installed_manifest="$installed_host/Contents/Helpers/KeiraSceneRenderer.app/Contents/Resources/KeiraSceneRenderer.json"
if [[ ! -f "$installed_manifest" ]]; then
  installed_manifest="$installed_host/Contents/Helpers/KEIRASceneRenderer.app/Contents/Resources/KEIRASceneRenderer.json"
fi
if [[ "$RENDERER_MODE" == mit && -f "$installed_manifest" && "${KEIRA_RENDERER:-}" != mit ]] &&
   [[ "$(plutil -extract schemaVersion raw "$installed_manifest" 2>/dev/null || true)" == 1 ]]; then
  fail "Existing compatibility renderer detected. Set KEIRA_RENDERER=mit explicitly to switch this installation."
fi

stage_directory="$(new_keira_stage "$dist_directory")" || fail "cannot reserve a private stage"
staged_bundle="$stage_directory/Keira-staged.app"
staged_provider_bundle="$stage_directory/KeiraWallpaperProvider-staged.app"
printf '==> Building and validating Keira bundles in %s\n' "$stage_directory"
# Only this installer owns the per-user lock. Xcode build daemons can
# outlive the build and otherwise keep descriptor 9 open after we exit.
KEIRA_PRIVATE_STAGE="${stage_directory##*/}" \
KEIRA_OPTIMIZE_LIVE_RENDERER="$optimize_renderer" ./script/build_and_run.sh 9>&- \
  --build-only \
  --staged \
  --configuration "$configuration"
verify_keira_stage "$staged_bundle" Keira || fail "invalid host at $staged_bundle"
verify_keira_stage "$staged_provider_bundle" KeiraWallpaperProvider ||
  fail "invalid provider at $staged_provider_bundle"

old_support="$HOME/Library/Application Support/KEIRA"
if [[ -d "$old_support" && ! -e "${provider_bundle%/*}" ]]; then
  provider_bundle="$old_support/KeiraWallpaperProvider.app"
  native_recovery_marker="$old_support/native-provider-update-recovery-pending"
fi
provider_directory="${provider_bundle%/*}"
[[ ! -L "$provider_directory" && ! -L "$provider_bundle" ]] || fail "unsafe provider location"
/bin/mkdir -p "$provider_directory"
installed_provider_bundle="$provider_bundle"
# Detect the old spelling by directory entry, even on case-insensitive APFS.
for candidate in "$old_support"/*WallpaperProvider.app; do
  if [[ "${candidate##*/}" == KEIRAWallpaperProvider.app ]]; then
    [[ ! -e "$legacy_provider_bundle" ]] || fail "multiple legacy providers found"
    legacy_provider_bundle="$candidate"
  fi
done
if [[ -e "$legacy_provider_bundle" ]]; then
  [[ ! -e "$provider_bundle" || "$legacy_provider_bundle" -ef "$provider_bundle" ]] || fail "both provider locations exist; leaving both intact"
  [[ -O "$legacy_provider_bundle" ]] &&
    verify_keira_stage "$legacy_provider_bundle" KEIRAWallpaperProvider &&
    [[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$legacy_provider_bundle/Contents/Info.plist")" == com.keiraengine.keira.wallpaper-provider ]] ||
    fail "cannot verify the previous wallpaper provider; leaving it intact"
  installed_provider_bundle="$legacy_provider_bundle"
fi

provider_pid="$(/usr/bin/pgrep -x '(KEIRA|Keira)WallpaperExtension' | /usr/bin/head -n 1 || true)"
provider_was_active=false
if [[ -n "$provider_pid" ]]; then
  provider_was_active=true
  if ! provider_process_is_stable_pid "$provider_pid"; then
    fail "one-time provider migration is waiting for the current embedded provider to exit naturally; the validated builds were left in dist/"
  fi
fi

# A path change requires registration even when the extension bytes match.
provider_payload_changed=true
if [[ "$installed_provider_bundle" == "$provider_bundle" && -d "$(extension_in_bundle "$provider_bundle")" ]]; then
  installed_fingerprint="$(unsigned_extension_fingerprint "$(extension_in_bundle "$provider_bundle")")" ||
    fail "the installed provider payload could not be fingerprinted"
  staged_fingerprint="$(unsigned_extension_fingerprint "$(extension_in_bundle "$staged_provider_bundle")")" ||
    fail "the staged provider payload could not be fingerprinted"
  if [[ "$installed_fingerprint" == "$staged_fingerprint" ]]; then
    provider_payload_changed=false
  fi
fi

# This opt-in applies only to a changed or relocating, validated extension owned by the
# current user. Never signal the desktop app, renderer or WallpaperAgent.
if [[ "$restart_provider" == true && "$provider_payload_changed" == true && "$provider_was_active" == true ]]; then
  [[ "$(/usr/bin/pgrep -x '(KEIRA|Keira)WallpaperExtension' || true)" == "$provider_pid" ]] &&
    [[ "$(/bin/ps -p "$provider_pid" -o uid= | /usr/bin/tr -d ' ')" == "$UID" ]] &&
    provider_process_is_stable_pid "$provider_pid" ||
      fail "cannot confirm a single provider at the stable path for this user"
  printf '%s\n' '==> Requesting a restart of the changed Keira wallpaper extension'
  /bin/kill -TERM "$provider_pid" || fail "the wallpaper extension did not accept the restart request"
  for (( attempt = 0; attempt < 80; attempt += 1 )); do
    provider_process_is_stable_pid "$provider_pid" || break
    sleep 0.1
  done
  if /usr/bin/pgrep -x '(KEIRA|Keira)WallpaperExtension' >/dev/null 2>&1; then
    fail "the provider is still active or has already relaunched; leaving both validated builds staged"
  fi
  provider_was_active=false
fi

provider_recovery_needed=false
if [[ "$provider_payload_changed" == false ]]; then
  /bin/rm -rf "$staged_provider_bundle" "$pending_provider_bundle"
  if [[ "$provider_was_active" == true ]]; then
    provider_registration_is_canonical ||
      fail "the live stable provider has a noncanonical PluginKit registration"
    printf '%s\n' '==> Provider payload unchanged; preserving its live process and signed container'
  elif ! provider_registration_is_canonical; then
    repair_provider_registration || fail "the stable provider registration could not be repaired"
    provider_recovery_needed=true
  fi
elif [[ "$provider_was_active" == true ]]; then
  [[ "$installed_provider_bundle" == "$provider_bundle" ]] ||
    fail "relocating the active provider requires --restart-provider; both builds remain staged"
  /bin/rm -rf "$pending_provider_bundle"
  /bin/mv "$staged_provider_bundle" "$pending_provider_bundle"
  printf '%s\n' '==> Provider update retained until its current process exits naturally'
else
  /bin/rm -rf "$previous_provider_bundle"
  if /usr/bin/pgrep -x '(KEIRA|Keira)WallpaperExtension' >/dev/null 2>&1; then
    fail "the provider started during staging; keeping the installed provider intact"
  fi
  normalize_keira_directory "$HOME/Library/Application Support"
  if [[ -e "$installed_provider_bundle" ]]; then
    /bin/mv "$installed_provider_bundle" "$previous_provider_bundle"
  fi
  if ! /bin/mv "$staged_provider_bundle" "$provider_bundle"; then
    [[ ! -e "$previous_provider_bundle" ]] || /bin/mv "$previous_provider_bundle" "$installed_provider_bundle"
    fail "the stable provider could not be installed"
  fi
  if ! register_application "$provider_bundle" || ! repair_provider_registration; then
    if /usr/bin/pgrep -x '(KEIRA|Keira)WallpaperExtension' >/dev/null 2>&1; then
      fail "provider started during registration; preserving the running bundle and backup"
    fi
    /bin/rm -rf "$provider_bundle"
    [[ ! -e "$previous_provider_bundle" ]] || /bin/mv "$previous_provider_bundle" "$installed_provider_bundle"
    provider_bundle="$installed_provider_bundle"
    repair_provider_registration || true
    fail "the new stable provider could not be registered; the previous provider was restored"
  fi
  /bin/rm -rf "$previous_provider_bundle" "$pending_provider_bundle"
  provider_recovery_needed=true
  printf '%s\n' '==> Installed the stable wallpaper provider container'
fi

verify_keira_stage "$staged_bundle" Keira || fail "the host changed before shutdown"
running_processes="$(live_host_processes)"
if [[ -n "$running_processes" ]]; then
  printf '%s\n' '==> Asking the current Keira app to quit normally'
  request_normal_quit || fail "the quit request failed; the validated host was left at $staged_bundle"
  wait_for_host_stack_to_exit ||
    fail "the host graphics stack did not exit safely; the validated host was left in place"
fi

normalize_keira_directory "$HOME/Library/Caches"
normalize_keira_directory "$HOME/Library/Caches" ShaderTranslations
normalize_keira_directory "$HOME/Library/Logs"
normalize_keira_directory "$HOME/Library/Screen Savers" .saver
printf '%s\n' '==> Installing the staged Keira host without touching the provider container'
verify_keira_stage "$staged_bundle" Keira || fail "the host changed before installation"
/bin/rm -rf "$previous_bundle" "$failed_bundle"
if [[ -e "$installed_host" ]]; then
  /bin/mv "$installed_host" "$previous_bundle"
fi
if ! /bin/mv "$staged_bundle" "$active_bundle"; then
  [[ ! -e "$previous_bundle" ]] || /bin/mv "$previous_bundle" "$active_bundle"
  fail "the staged host could not be installed; the previous host was restored"
fi
register_application "$active_bundle" || {
  /bin/mv "$active_bundle" "$failed_bundle"
  [[ ! -e "$previous_bundle" ]] || /bin/mv "$previous_bundle" "$active_bundle"
  fail "Launch Services could not register the updated Keira host"
}

if [[ "$provider_recovery_needed" == true ]]; then
  mark_native_provider_recovery_pending
fi

printf '%s\n' '==> Launching the updated Keira app'
if ! /usr/bin/open -g "$active_bundle" --args --launch-hidden || ! wait_for_keira_to_launch; then
  [[ -z "$(live_host_processes)" ]] || fail "launch unconfirmed; leaving the running host and rollback bundle in place"
  clear_native_provider_recovery_pending
  /bin/mv "$active_bundle" "$failed_bundle"
  if [[ -e "$previous_bundle" ]]; then
    /bin/mv "$previous_bundle" "$active_bundle"
    register_application "$active_bundle" || true
    /usr/bin/open -g "$active_bundle" --args --launch-hidden || true
    fail "the updated host did not launch; the previous host was restored"
  fi
  fail "the updated host did not launch; the failed build was kept at $failed_bundle"
fi

if [[ "$provider_was_active" == true ]]; then
  sleep 1
  provider_process_is_stable_pid "$provider_pid" ||
    fail "the stable provider process did not survive the host-only update"
  printf 'Preserved live wallpaper provider PID %s across the Keira update.\n' "$provider_pid"
fi

archive_previous_host
/bin/rmdir "$stage_directory" || true

if [[ -d "$pending_provider_bundle" ]]; then
  printf 'Provider update pending. Rerun when dormant or use --restart-provider for an explicit restart. Staged at %s\n' \
    "$pending_provider_bundle"
fi
printf '%s\n' 'Keira live update completed.'
