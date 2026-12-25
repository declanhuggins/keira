# Native presentation acceptance

Run the full project check and install the signed provider through the safe live
updater. Record the installed executable hash and extension PID before testing.
Model-layer geometry and a successful build do not prove remote presentation.

First build the optional compositor fixture with
`./NativeWallpaperExtension/script/build_presentation_probe.sh` and open the
reported `.app`. Verify that all four colored quadrants fill its video area and
the white circle moves, then use **Refresh presentation 100 times** and verify
that both coverage and motion persist. Resize the window, move it between displays
with different backing scales if available, and exercise Pause/Resume and sleep/wake.
The status label reports the actual renderer timebase, scale, refresh count, and
last lifecycle event. The fixture runs the production `MoviePlayback`, including
compressed H.264 decode and video-layer configuration, through an actual
CAContext/CALayerHost. Its host uses WallpaperExtensionKit's origin anchor and
hosted-context resizing contract. It generates and cleans up its own temporary
movie without touching wallpaper settings or the user's library.
The content viewport uses the window's backing scale. Recovery first perturbs
the transport root's bounds and center position, then verifies that content
still fills the host after restoring an origin-anchored viewport. The automated
geometry test also changes only the exported root's bounds, without another
Keira callback. Its frame origin must stay at zero, the still must cover the
viewport immediately, and the incoming Scene in Fill mode must remain centered
and cover the display without changing its drawable size.
Quit the fixture after testing. This check verifies remote video-layer
preservation; the real WallpaperAgent checks below remain required.

Use a recognizable moving video with artwork visible at all four edges. On each
supported macOS release and supported display arrangement, verify:

| Scenario | Required result |
| --- | --- |
| Restart, first macOS session, and subsequent lock | The live wallpaper fills the display at its intended crop and keeps moving; no black quadrant or provider reselection |
| Lock from a paused/occluded desktop | Lock Screen motion starts and fills the display |
| Close lid for 15 seconds, reopen before unlocking; repeat 10 times | Every moving Lock Screen fills the display, including repeated context reuse |
| Sleep while already locked, then wake | Presentation repairs without requiring an unlock, app relaunch, or provider reselection |
| Unlock, then lock/close the lid again within two seconds | Interrupting the desktop pause animation cannot leave the next Lock Screen frozen |
| Disconnect/reconnect an external display, both awake and asleep | Each display uses its own geometry; removed surfaces release their resources |
| Change display scaling, rotate a supported external display, and switch Spaces | Correct crop/scale on each surface; no cross-display geometry or black surface |
| Open/close Wallpaper Settings during these transitions | Preview stays correctly sized and cannot pause or resize live surfaces |
| Switch video/image/opt-in Scene content during wake | New content reaches the stable root; recovery keeps rendering and selection intact |

For restart testing, save work and restart normally. With FileVault enabled,
distinguish Apple's initial disk-unlock prompt from the macOS Lock Screen after
the disk is unlocked: the wallpaper extension cannot run at the former. After
sign-in, lock immediately without opening Keira or Wallpaper Settings. Verify
full coverage and visible motion, then repeat after one lid-close/wake cycle.
Record the fresh extension PID and `[startup-presentation]` mode/activity; the
first `[startup-policy]` must reflect that mode and current preferences, without
requiring a subsequent XPC update to correct stale desktop pause state.

After each event, inspect the unified log with
`log show --last 5m --predicate 'subsystem == "com.keiraengine.keira.wallpaper-extension"'`. Expect a bounded `[presentation-recovery]` event burst and one settled
refresh, with the same context ID for a retained surface and the current bounds
and scale. `transportBounds` must match the content viewport in points;
`transportPosition` and `transportAnchor` must remain zero, including when a new
laptop surface is acquired after clamshell sleep. Idle operation must
produce no repeated recovery. An invalidated
surface must stop recovery; reacquisition of a recreated surface must not execute
work from its previous incarnation.

On a Retina display whose current mode has 1800×1169 logical dimensions and
3600×2338 backing pixels, both the initial `wake` recovery and later XPC recovery
must report scale 2. A 1→2 transition without an actual display-mode change is a
failure: the wake fallback must not temporarily overwrite the correct scale.
`./NativeWallpaperExtension/script/test_geometry.sh` covers this calculation and
repeated reconciliation with generated geometry. It also covers media layout
after final frame/scale assignment, repair when those public values are already
correct, and layout after reparenting. Physical sleep/wake coverage still
requires the visual scenarios above; matching model bounds alone cannot verify
AVFoundation's internal video placement.

Visual failures remain release blockers even if these logs show valid geometry.
Retain the event timestamps, OS/build, display arrangement, and image/video
evidence with the test report; do not infer a passing result from a user's unlock
or from extension liveness alone.
