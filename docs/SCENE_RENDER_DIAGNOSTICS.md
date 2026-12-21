# Scene render diagnostics

`script/export_scene_render.py` renders a Scene wallpaper in an isolated provider process and exports PNG frames without changing Keira's active wallpaper. It records the provider/runtime hashes and verifies that the system `WallpaperAgent` process set is unchanged.

For branch-sensitive shader diagnostics, set `KEIRA_SCENE_WINDOWS_BRANCHES=1`
in the helper environment to select HLSL and HLSL_SM40 conditionals during
translation. This still uses the GLSL front end and existing coordinate
corrections. Leave it unset for normal playback. Compare identical timestamps,
settings and input paths before considering a per-shader change.

For load comparisons use the same helper, toggling
`KEIRA_SCENE_TRANSLATION_CACHE=1` and `KEIRA_SCENE_ASYNC_SNAPSHOT=1`. Measure
the matching ready token separately from atomic PNG publication. Check the
provider log for `[WE-Translation] disk hit` and compare both fresh launches
and repeat switches.

Basic capture:

```sh
./script/export_scene_render.py \
  --id 3381829256 \
  --output /tmp/keira-scene-3381829256
```

Capture with Keira's bundled renderer and inspect a suspicious object effect chain:

```sh
./script/export_scene_render.py \
  --id 1540435040 \
  --runtime dist/Keira.app/Contents/Helpers/KeiraSceneRenderer.app \
  --object Heart \
  --diagnostic-frame 20 \
  --frame-stages \
  --output /tmp/keira-heart-diagnostic
```

`--runtime` is optional after `./script/build_and_run.sh --build-only`; the
exporter discovers that bundled helper, then renderer-only Debug/Release builds,
in that order. It never requires a separately installed runtime.

Useful deterministic inputs:

- `--parallax X Y` forces centered parallax displacement, which makes pointer-edge comparisons repeatable.
- `--audio-level 0.8` feeds a fixed synthetic spectrum without starting system-audio capture.
- `--property NAME=VALUE` applies a Wallpaper Engine user-property override and may be repeated.
- `--frame-after-object ID` exports the scene framebuffer immediately after a specific object renders.

The output directory contains `provider.log`, readiness/session descriptors, final frames, optional `intermediate-render-targets/`, and `summary.json`. The tool terminates only the provider child PID it launched. System audio is disabled and the isolated wallpaper is muted unless a deterministic `--audio-level` is supplied.

## Corpus capture

Use the sequential corpus runner for compatibility batches. It skips Video and
Web projects, isolates every Scene in its own provider process, scans logs for
hard diagnostics, resolves stale Steam folder IDs through the manifest's
`workshopid`, and writes an incremental `corpus-summary.json`:

```sh
./script/audit_scene_corpus.py \
  3087210115 3370748890 3347416586 \
  --output /tmp/keira-scene-corpus
```

Captures are deliberately not parallelized: concurrent Metal providers distort
performance observations and create memory pressure that normal playback does
not encounter.

## Steady-state performance

Use the sequential performance profiler when capture duration is not enough to
tell cold shader compilation apart from ongoing renderer cost:

```sh
./script/profile_scene_renderer.py \
  3178494590 3335365971 \
  --runtime .build/scene-renderer-standalone/Debug/output/KEIRASceneRenderer.app \
  --warmup-seconds 5 \
  --measure-seconds 15 \
  --output /tmp/keira-scene-performance
```

For each Scene, the profiler records launch-to-first-frame time and shader
compiles before readiness separately. It then excludes a post-readiness warm-up
window and aggregates Metal command-buffer GPU time, delivered frame pace, and
provider CPU/memory samples only from the later steady interval. Runs are
sequential, muted, non-interactive, fixed at 30 FPS by default, and use the same
quality/scaling configuration as `export_scene_render.py`. The profiler sends
markers through the provider's live command pipe and terminates only its owned
child PID; it does not switch the active wallpaper or contact `WallpaperAgent`.

Pass `--internal-scale 0.6` for a second run that renders at the floor used by
Keira's dynamic-resolution controller and upscales with MetalFX Spatial. Keeping
native and scaled runs in separate output directories makes their runtime hash,
startup cost, GPU time, pace, and CPU samples directly comparable.

`--effect-identity-elision 0` and
`--material-prepass-cache-stable-rt 0` provide same-binary rollback controls for
those renderer optimizations. `--cpu-scopes` and `--effect-profile` add detailed
exit-time diagnostics and therefore are intentionally opt-in; throughput A/B
runs should leave them disabled.

Use the [desktop playback comparison](DESKTOP_PLAYBACK_BENCHMARK.md) to compare
Keira and WallpaperMachine on the same display, wallpaper, and power settings.
It accounts for the app and its active helpers during live desktop playback.
