#!/usr/bin/env bash
set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repository_root="$(cd "$script_directory/../.." && pwd -P)"
update_script="$repository_root/script/update_live.sh"
build_script="$repository_root/script/build_and_run.sh"

fail() {
  echo "LiveUpdateScriptTests: $*" >&2
  exit 1
}

[[ -f "$update_script" ]] || fail "missing update_live.sh"
[[ -f "$build_script" ]] || fail "missing build_and_run.sh"

/usr/bin/grep -Fqx 'active_bundle="/Applications/Keira.app"' "$update_script" &&
  /usr/bin/grep -Fq 'APP_BUNDLE="$DIST_DIR/Keira.app"' "$build_script" ||
  fail "the installed app and local build must use Keira.app"

/usr/bin/grep -q '^optimize_renderer=1$' "$update_script" &&
  /usr/bin/grep -q 'KEIRA_OPTIMIZE_LIVE_RENDERER="\$optimize_renderer"' "$update_script" &&
  /usr/bin/grep -q 'KEIRA_OPTIMIZE_LIVE_RENDERER:-0' "$build_script" ||
  fail "live updates should use an optimized Scene helper by default"

/usr/bin/grep -Fq './script/build_and_run.sh 9>&-' "$update_script" ||
  fail "Xcode build daemons must not inherit the live update lock"

/usr/bin/grep -q 'PROVIDER_HOST_BUNDLE=' "$build_script" ||
  fail "the build must produce the stable provider host"
/usr/bin/grep -q 'PROVIDER_HOST_EXTENSIONS=' "$build_script" ||
  fail "the provider host extension directory is missing"
/usr/bin/grep -q 'ProviderHost/main.c' "$build_script" ||
  fail "the provider host executable must be source-built"
if /usr/bin/grep -q 'APP_EXTENSIONS=' "$build_script"; then
  fail "the frequently updated Keira host must not embed the provider"
fi

/usr/bin/grep -Fqx 'provider_bundle="$HOME/Library/Application Support/Keira/KeiraWallpaperProvider.app"' "$update_script" ||
  fail "the stable provider installation path is missing"
/usr/bin/grep -Fq 'installed_provider_bundle="$legacy_provider_bundle"' "$update_script" &&
  /usr/bin/grep -Fq 'verify_keira_stage "$legacy_provider_bundle" KEIRAWallpaperProvider' "$update_script" ||
  fail "migration must validate the old provider before moving it"
/usr/bin/grep -Fq '/bin/ps -p "$pid" -ww -o comm=' "$update_script" ||
  fail "provider PID checks must preserve spaces in Application Support paths"
/usr/bin/grep -q 'unsigned_extension_fingerprint' "$update_script" ||
  fail "live updates must distinguish host-only and provider-payload updates"
/usr/bin/grep -q 'provider_process_is_stable_pid' "$update_script" ||
  fail "live updates must validate the exact stable provider process"
/usr/bin/grep -q 'provider_registration_is_canonical' "$update_script" ||
  fail "live updates must reject duplicate same-identity provider paths"
/usr/bin/grep -q 'repair_provider_registration' "$update_script" ||
  fail "dormant providers must repair a missing or obsolete registration"
/usr/bin/grep -q 'pending_provider_bundle=' "$update_script" ||
  fail "active provider-code updates must have a durable pending path"
/usr/bin/grep -q '/bin/mv "\$staged_provider_bundle" "\$pending_provider_bundle"' "$update_script" ||
  fail "provider-code updates must defer while the provider is active"
/usr/bin/grep -q 'Provider payload unchanged; preserving its live process and signed container' "$update_script" ||
  fail "host-only updates must preserve the stable provider container"
/usr/bin/grep -q 'Preserved live wallpaper provider PID' "$update_script" ||
  fail "host-only updates must verify provider PID continuity"

if /usr/bin/grep -Eq 'killall|pkill|kill -9|pluginkit -r.*provider_was_active' "$update_script"; then
  fail "the updater must not force-kill or unregister an active provider"
fi

/usr/bin/grep -q 'mark_native_provider_recovery_pending' "$update_script" ||
  fail "provider installation must request post-launch recovery verification"

/usr/bin/grep -q '^restart_provider=false$' "$update_script" ||
  fail "provider restarts must be opt-in"
/usr/bin/grep -Fq 'if [[ "$restart_provider" == true && "$provider_payload_changed" == true && "$provider_was_active" == true ]]' "$update_script" ||
  fail "provider restart requires an explicit request and a changed, active provider"
/usr/bin/grep -Fq 'provider_process_is_stable_pid "$provider_pid" ||' "$update_script" ||
  fail "provider restart must verify the stable extension path"
/usr/bin/grep -Fq 'the provider is still active or has already relaunched' "$update_script" ||
  fail "a provider that remains active must prevent replacement"

(
  source "$repository_root/script/live_staging.sh"
  fixture="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/KeiraStageTests.XXXXXXXX")"
  trap '/bin/rm -rf "$fixture"' EXIT
  support="$fixture/Application Support"
  mkdir -p "$support/KEIRA"
  touch "$support/KEIRA/preserved"
  normalize_keira_directory "$support"
  if [[ -e "$support/Keira" ]]; then
    [[ "$(ls -1 "$support")" == Keira && -f "$support/Keira/preserved" ]] ||
      fail "case-only migration must preserve the original directory"
  else
    [[ -f "$support/KEIRA/preserved" ]] || fail "lost case-sensitive storage"
  fi
  normalize_keira_directory "$support"
  mkdir -p "$fixture/KEIRA.saver/Contents" "$fixture/KEIRAShaderTranslations"
  cp "$repository_root/ScreenSaver/Resources/Info.plist" "$fixture/KEIRA.saver/Contents/"
  touch "$fixture/KEIRAShaderTranslations/preserved"
  normalize_keira_directory "$fixture" .saver
  normalize_keira_directory "$fixture" ShaderTranslations
  if [[ -e "$support/Keira" ]]; then
    [[ -f "$fixture/KeiraShaderTranslations/preserved" ]] || fail "lost shader cache"
    ls -1 "$fixture" | grep -Fxq KeiraShaderTranslations || fail "shader cache casing"
    ls -1 "$fixture" | grep -Fxq Keira.saver || fail "screen saver casing"
  else
    [[ -d "$fixture/KEIRA.saver" && -f "$fixture/KEIRAShaderTranslations/preserved" ]] ||
      fail "moved case-sensitive files"
  fi
  dist="$fixture/Build products"
  first="$(new_keira_stage "$dist")"
  second="$(new_keira_stage "$dist")"
  [[ "$first" != "$second" ]] || fail "live updates shared a stage"
  name="${first##*/}"
  [[ "$(keira_stage_output "$dist" "$name" --build-only true)" == "$first" ]] ||
    fail "the builder did not select the reserved stage"
  /bin/ln -s "$first" "$dist/.keira-live.abcdefgh"
  for bad in '' '../target' "$first" '.keira-live.abcdefgh' '.keira-live.missing1'; do
    if keira_stage_output "$dist" "$bad" --build-only true; then fail "accepted unsafe stage"; fi
  done
  if keira_stage_output "$dist" "$name" run true || keira_stage_output "$dist" "$name" --build-only false; then
    fail "private stage was available for a non-staged build"
  fi
  for bundle in Keira-staged.app KeiraWallpaperProvider-staged.app; do
    /bin/mkdir -p "$first/$bundle/Contents/MacOS" "$dist/$bundle" "$second/$bundle"
    /usr/bin/touch "$first/$bundle/Contents/checked"
    /bin/rm -rf "$dist/$bundle" "$second/$bundle"
    [[ -e "$first/$bundle/Contents/checked" ]] || fail "parallel build disturbed the live stage"
  done
  if keira_stage_output "$dist" "$name" --build-only true; then fail "reused a populated stage"; fi
  host="$first/Keira-staged.app"
  /bin/cp /usr/bin/true "$host/Contents/MacOS/Keira"
  if verify_keira_stage "$host" Keira; then fail "accepted an incomplete host"; fi
  /usr/bin/touch "$host/Contents/Info.plist"
  if verify_keira_stage "$host" Keira 2>/dev/null; then fail "accepted an unsigned host"; fi
  (
    lock_keira_live_update "$fixture/locks" || fail "could not acquire the initial lock"
    if (lock_keira_live_update "$fixture/locks"); then fail "overlapping installation allowed"; fi
  )
  lock_keira_live_update "$fixture/locks" || fail "the updater left a stale lock"
)

echo "LiveUpdateScriptTests: passed"
