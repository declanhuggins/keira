# Keira comparison weekend • December 19–20, 2026

These are manual jobs. Nothing wakes the Mac, contacts the desktop, launches software or captures the screen on a timer. Keep output outside the repository. Do not publish user or Workshop content.

## 1. Saturday • compare fidelity on the Mac and Windows desktop

- [ ] With both computers available, confirm the signed-in desktop session and Wallpaper Engine version. Record the Mac build, GPU, OS and shared-asset build. Use an isolated display with notifications and personal content out of view. Check project hashes, aspect ratio and property values on both hosts first.
- [ ] Preflight the [paired capture](SCENE_AB_TESTING.md#build-a-private-comparison-gallery) on one shared Scene, then run the remaining cases. Start with 2064316482 (water mask), 1704469491 (shine), 3381829256 (blink), 2836396852 (sprites) and 2081009591 (parallax). Substitute only if missing and record why. Include a separate model with near directional shadows, a reflective surface, a spotlight with scatter, and HDR highlights. Leave SceneScript disabled for baseline captures.
- [ ] Compare first meaningful frame, clipping, incorrect layers, animation, text, texture-video timing, shadows and visible seams. Review stills at 0.75, 2.5 and 5 seconds plus nine seconds of motion. Record synchronized pixel errors only for deterministic regions. Score nondeterministic motion by human inspection. Flag broken or static renders before ranking resource use.
- [ ] Record items attempted, skipped, fully matched, visually different and failed. Record macOS and Windows independently. Keep the private gallery local. A Windows machine with different hardware provides a visual reference only.

## 2. Saturday • compare resources on one Mac

Run `python3 script/weekend_benchmark.py plan` to see the work. The first pass can use one visible effects case (six trials, four minutes plus setup). The full matrix takes at least 64 minutes. Use optimized release builds on the same computer. Record observed versions. Keep target rate, display mode, brightness, power source, scaling, quality, crop, input and audio fixed. Shut down the previous player normally between apps. Recording tools and thumbnail grids must stay closed during process sampling.

```sh
RUN="$HOME/Documents/Keira-Benchmarks/2026-12-19"
python3 script/weekend_benchmark.py prepare "$RUN" --machine laptop \
  --workload effects --source "$MATCHED_FILE" --assets "$ASSET_BUILD" --display "$DISPLAY_MODE"
python3 script/weekend_benchmark.py sample "$RUN" --case effects-visible \
  --app keira --version "$KEIRA_BUILD" --source "$MATCHED_FILE" \
  --process "host=$KEIRA_PID" --process "scene=$SCENE_PID"
python3 script/weekend_benchmark.py report "$RUN"
```

- [ ] Prepare `effects`, `particles`, `video` and `web` with the matched package, video or offline project archive. Run on AC, Low Power Mode off. For each workload verify visible, paused, fully covered and post-wake states independently. Inspect the desktop before recording each case.
- [ ] Follow the next file in the report. Each case runs Keira, WallpaperMachine, WallpaperMachine, Keira, Keira, WallpaperMachine. Supply each app's current PIDs including separate renderer/WebKit processes. Give each process a stable role. Verify app ownership. Never count a missing helper as zero cost.
- [ ] Save medians of app CPU, physical footprint and wakeups. Separately measure delivered frame rate, p95 frame intervals, hitch count and first-frame latency with Instruments. If including measured FPS, supply both `--observed-fps` and `--fps-method` for all matching trials. Compare compositor cost separately. A target rate or an encoded video frame rate cannot establish delivery.
- [ ] The [sampler](DESKTOP_PLAYBACK_BENCHMARK.md) uses schema 2. Recollect older samples because their CPU times used Mach ticks without conversion.

## 3. Sunday • power, thermals and reliability

- [ ] Unplug the Mac after matching starting charge and temperature. Compare a static baseline, Keira and WallpaperMachine in alternating 20-minute blocks, three repetitions each. Keep display brightness fixed. Log charge change, Low Power Mode, thermal state, dropped frames, thermal interventions and wall time. Record battery discharge separately from any process energy estimates.
- [ ] For unattended measurement, verify one app and the selected workload, then reuse the sample command above with `soak` in place of `sample`. It saves six ten-minute intervals to a new directory, validates process identity throughout and stops on permission, process or power changes. It does not automate other apps or disable sleep.
- [ ] After the 60-minute continuous Scene soak, run a separate recovery pass. Switch Spaces and displays, cover the desktop, lock, wake, and resume. Track peak footprint, recovery time and stuck or blank frames. Record failures in the denominator.
- [ ] Compare Keira's previous build and the new one at matched settings. Report uncertainty and regressions by workload. Any performance claim must name hardware, version, settings, sample count, visual failures and delivered frame rate. Restore normal wallpaper, display, power and notification preferences when finished.

