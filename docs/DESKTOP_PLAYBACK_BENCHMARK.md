# Keira and WallpaperMachine playback comparison

Use the two shipping apps in a logged-in macOS desktop session. Keira's
[isolated provider profiler](SCENE_RENDER_DIAGNOSTICS.md#steady-state-performance)
explains startup, shader, and GPU costs inside a Scene renderer. The desktop
sampler measures the app and its active helpers on the actual wallpaper
playback path.

The comparison starts with [WallpaperMachine v1.19.0](https://github.com/MMFoundation/WallpaperMachine/releases/tag/v1.19.0).
Its [Scene regression notes](https://github.com/MMFoundation/WallpaperMachine/blob/main/docs/testing/scene-regressions.md)
document exact-image and scenario tests within its renderer. The power-budget
figures for idle wakeups and footprint on the WallpaperMachine homepage are
for its sibling [OhMyShot](https://www.wallpapermachine.app/#faq). A Keira
comparison needs new matched captures.

## Results to fill in

| Check | Workload | Keira | WallpaperMachine 1.19.0 |
| --- | --- | --- | --- |
| Rendering and delivered frames | Matched multi-effect Scene, particle-heavy Scene, H.264 video, and offline Web project | Pending | Pending |
| Process CPU, wakeups, and memory | Visible and paused playback on the same Mac | Pending | Pending |
| Battery runtime | Repeated unplugged runs with matched settings and a static desktop baseline | Pending | Pending |

## Match the workload

1. Run one app at a time on the same Mac and macOS build. Use release builds
   and keep only the same display set enabled. Fix output pixel size, macOS
   scaling, refresh rate, brightness, HDR, thermal conditions, power source,
   and Low Power Mode. Keep the library, animated previews, and downloads
   closed during desktop sampling.
2. Import the same wallpaper files and use the same Wallpaper Engine shared
   asset revision. Record the Workshop ID and a hash of the imported package
   or media file. Keep authored properties, pointer and media inputs, crop,
   playback speed, target FPS, and internal render scale matched. If an app
   cannot expose a matched runtime setting, record it and compare the runs
   as separate workload configurations.
3. Test a Scene with multiple effects, a texture-video or particle-heavy
   Scene, a local video, and an offline Web wallpaper. Capture visible
   playback first. Repeat separate captures while paused, while one display
   is covered, after unplugging with matching reduced-quality settings, and
   after wake or unlock. If the wallpaper is a still or visually incomplete,
   report the rendering failure alongside any process measurements.
4. Save visual evidence using the [Scene capture contract](SCENE_AB_TESTING.md#capture-contract).
   Check authored motion and layout before interpreting a lower resource
   reading as a rendering improvement. Keep screenshots, screen recording,
   and Instruments outside the process-sampling window.

Create one workload JSON per wallpaper and condition. Use the same file for
both apps. The following describes an example configuration.

```json
{
  "host": "lab-mac-1",
  "wallpaper": "Workshop 3326873240",
  "wallpaperRevision": "replace with the measured package SHA-256",
  "state": "visible, one display, fresh load",
  "displayMode": "1920x1080 output, 60 Hz, SDR, fixed brightness",
  "settings": {
    "targetFPS": 30,
    "internalScale": 1.0,
    "scaling": "fill",
    "speed": 1.0,
    "properties": "defaults",
    "sharedAssets": "replace with the installed Wallpaper Engine build",
    "audioResponse": false,
    "mediaIntegration": false,
    "pointer": "stationary, interaction off",
    "lowPowerMode": false
  }
}
```

## Sample playback

Use Activity Monitor to find the host and wallpaper processes. For Keira
Scenes include `Keira` and every active `KeiraSceneRenderer` for the workload.
For Web include the app's dedicated WebKit content and GPU processes in
both apps when attributable. For WallpaperMachine Scenes the native
renderer is in the app process. Record any attribution gaps. Optionally
capture `WindowServer` as `compositor` in both runs when permissions allow.
It is a system process and stays outside the application total.

Set the paths and PID variables to your workload manifest, output directory,
and current processes before running these examples. The output directory
must already exist. Repeat each app at least three times, alternating app
order to reduce warm-cache and thermal effects.

```sh
python3 script/profile_desktop_playback.py sample \
  --app keira --version "$KEIRA_BUILD" \
  --workload "$WORKLOAD_JSON" --output "$CAPTURE_DIR/keira-1.json" \
  --process "host=$KEIRA_PID" --process "scene=$KEIRA_SCENE_PID" \
  --settle 10 --duration 30

python3 script/profile_desktop_playback.py sample \
  --app wallpapermachine --version 1.19.0 \
  --workload "$WORKLOAD_JSON" --output "$CAPTURE_DIR/wallpapermachine-1.json" \
  --process "host=$WALLPAPERMACHINE_PID" --settle 10 --duration 30

python3 script/profile_desktop_playback.py compare \
  "$CAPTURE_DIR"/keira-*.json "$CAPTURE_DIR"/wallpapermachine-*.json
```

The sampler reads macOS process accounting without starting, stopping, or
reconfiguring the apps. It measures interval CPU, interrupt wakeups and
package-idle wakeups per second, and the median and sampled peak physical
footprint. CPU percentage uses 100% per logical core. The app footprint is
the sum of the selected processes' footprints at each sample; shared
resources may be counted more than once. A process exiting, being replaced
or becoming inaccessible invalidates the sample. When testing a policy
that removes a helper, set the test condition first and sample the process
set that remains stable once the policy has taken effect.

The comparison rejects mixed workload manifests, macOS builds, power
sources, timing, compositor scope, FPS methods, and per-app builds or
process roles. It reports the median of each app's trials along with the
included process roles. Keep the individual captures to show variation.

## Frame delivery and battery

- For Scene presentation cadence, use the Metal and Display instruments from
  Apple's [Game Performance trace](https://developer.apple.com/documentation/xcode/analyzing-the-performance-of-your-metal-app).
  Count drawable presentations for the wallpaper's surface over a steady
  interval and record the rate and frame-time spread. Use equivalent
  presentation evidence for Web and Video. Record verified comparable rates
  with the same exact `--fps-method` and each run's `--observed-fps`.
  Renderer command-buffer completion rate is a separate metric.
- To estimate power on Apple silicon, use a separate authorized macOS
  `powermetrics` capture with `--samplers cpu_power,gpu_power,battery,thermal`,
  `--sample-rate 1000`, and the same sample count per trial. Capture the same
  static desktop with neither app rendering as a baseline. Compare
  estimated CPU/GPU power on that Mac and log thermal or battery regime
  changes. Process CPU, wakeups, and footprint alone cannot establish battery
  life. A battery-runtime claim needs longer repeat discharge trials at
  matched brightness and workload with the same battery conditions.
- To test actual sleep and lock behavior, record renderer activity before
  the transition and verify it suspends and resumes correctly. Sample
  stable phases while the Mac is awake. Use system energy or wake traces
  for suspended intervals.
