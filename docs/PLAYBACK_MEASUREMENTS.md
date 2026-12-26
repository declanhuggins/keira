# Playback measurements

Compare visual output against Wallpaper Engine on Windows. Measure CPU, memory and power on the same Mac so hardware differences do not skew the results. Keep recordings outside the repository.

## Visual comparison

Confirm both players use the same project, shared assets, settings and display geometry. Follow the [paired capture procedure](SCENE_AB_TESTING.md#build-a-private-comparison-gallery). Include motion, interactive effects and lighting.
- Compare first meaningful frame, clipping, incorrect layers, animation, text, texture-video timing, shadows and visible seams. Review stills at 0.75, 2.5 and 5 seconds plus nine seconds of motion. Record synchronized pixel errors only for deterministic regions. Score nondeterministic motion by human inspection. Flag broken or static renders before ranking resource use.
- Record items attempted, skipped, fully matched, visually different and failed. Record macOS and Windows independently. Keep the private gallery local. A Windows machine with different hardware provides a visual reference only.

## Resource use on one Mac

Run `python3 script/playback_benchmark.py plan` to list the trials. The first pass can use one visible effects case (six trials, four minutes plus setup). The full matrix takes at least 64 minutes. Use optimized release builds on the same computer. Record observed versions. Keep target rate, display mode, brightness, power source, scaling, quality, crop, input and audio fixed. Shut down the previous player normally between apps. Recording tools and thumbnail grids must stay closed during process sampling.

```sh
RUN="$HOME/Documents/Keira-Benchmarks/$(date +%Y-%m-%d)"
python3 script/playback_benchmark.py prepare "$RUN" --machine laptop \
  --workload effects --source "$MATCHED_FILE" --assets "$ASSET_BUILD" --display "$DISPLAY_MODE"
python3 script/playback_benchmark.py sample "$RUN" --case effects-visible \
  --app keira --version "$KEIRA_BUILD" --source "$MATCHED_FILE" \
  --process "host=$KEIRA_PID" --process "scene=$SCENE_PID"
python3 script/playback_benchmark.py report "$RUN"
```

- Prepare `effects`, `particles`, `video` and `web` with the matched package, video or offline project archive. Run on AC, Low Power Mode off. For each workload verify visible, paused, fully covered and post-wake states independently. Inspect the desktop before recording each case.
- Follow the next file in the report. Each case runs Keira, WallpaperMachine, WallpaperMachine, Keira, Keira, WallpaperMachine. Supply each app's current PIDs including separate renderer/WebKit processes. Give each process a stable role. Verify app ownership. Never count a missing helper as zero cost.
- Save medians of app CPU, physical footprint and wakeups. Separately measure delivered frame rate, p95 frame intervals, hitch count and first-frame latency with Instruments. If including measured FPS, supply both `--observed-fps` and `--fps-method` for all matching trials. Compare compositor cost separately. A target rate or an encoded video frame rate cannot establish delivery.
- The [sampler](DESKTOP_PLAYBACK_BENCHMARK.md) uses schema 2. Recollect older samples because their CPU times used Mach ticks without conversion.

## Power, thermals and reliability

- Unplug the Mac after matching starting charge and temperature. Compare a static baseline, Keira and WallpaperMachine in alternating 20-minute blocks, three repetitions each. Keep display brightness fixed. Log charge change, Low Power Mode, thermal state, dropped frames, thermal interventions and wall time. Record battery discharge separately from any process energy estimates.
- For unattended measurement, verify one app and the selected workload, then reuse the sample command above with `soak` in place of `sample`. It saves six ten-minute intervals to a new directory, validates process identity throughout and stops on permission, process or power changes. It does not automate other apps or disable sleep.
- After the 60-minute continuous Scene soak, run a separate recovery pass. Switch Spaces and displays, cover the desktop, lock, wake, and resume. Track peak footprint, recovery time and stuck or blank frames. Record failures in the denominator.
- Compare Keira's previous build and the new one at matched settings. Report uncertainty and regressions by workload. Any performance claim must name hardware, version, settings, sample count, visual failures and delivered frame rate. Restore normal wallpaper, display, power and notification preferences when finished.
