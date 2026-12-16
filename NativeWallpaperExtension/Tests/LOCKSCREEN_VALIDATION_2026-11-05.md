# Lock Screen video-layout validation — 2026-11-05

Environment: macOS 27.3 (26C5035r), built-in Retina display, 1800 × 1169
logical points and 3600 × 2338 backing pixels. The selected content remained
Africa and the Middle East, entry `40812BEC-672B-5392-BBD8-65AD1381619A`, using
the existing immutable `wallpaper.F80C14E1-4530-4D32-9F38-92421E8C6927.mov`.

## Observed failure

The existing provider's public root/video geometry was correct, but the
AVFoundation video container's actual model and presentation sublayer transforms
retained unit scale and translation `(900, 584.5)`: exactly half the viewport.
Calling public `setNeedsLayout()` and `layoutIfNeeded()` on the existing
AVSampleBufferDisplayLayer, with implicit actions disabled, changed that
transform to scale `1.29889` and translation `(129.889, 174.701)` without
replacing the decoder, video layer, or remote context. These numbers describe
this asset's aspect-fill layout, not constants used by the fix.

An independent display-query defect was also reproduced. Both display bounds
and the legacy `CGDisplayPixelsWide/High` reported 1800 × 1169, whereas the
current display mode reported logical 1800 × 1169 and backing 3600 × 2338.
The old fallback therefore published scale 1 during wake before explicit XPC
destination data restored scale 2.

## Correction

- Derive backing scale from the current display mode's backing/logical
  dimensions. Retain the last valid geometry when mode data is unavailable or
  inconsistent; explicit XPC destinations still take precedence.
- Invalidate and finish media layout after assigning final frame and scale,
  including equal-value geometry updates. Repeat layout after the presentation
  root is attached to its remote context during installation and recovery.
- Keep implicit actions disabled and preserve the renderer and context. No
  private AVFoundation descendant is modified by production code.

Regression coverage includes repeated Retina wake fallbacks, non-Retina and
rotated displays, invalid mode data, explicit destination precedence, stale
media layout with already-correct public geometry, and final-parent ordering.

## Build and live validation

`./script/codex_check.sh --full` passed: 685 Swift tests, two Swift Testing
display-routing tests, 44 Companion tests, 42 portable iOS tests, native
geometry/startup/video tests, 46 Scene renderer tests, signed packaging checks,
and the iOS build. The first full run hit an unrelated Scene readiness fixture
deadline; its targeted rerun and the complete subsequent full check passed.

`./script/update_live.sh --release` installed and relaunched the Release host
and stable provider. The old provider's surfaces were released before its
replacement. Strict signature validation passed for both installed bundles.
Installed extension PID 2652 retained desktop context 4200403122 during the
following checks:

1. Fresh provider acquisition: correct model and presentation video-container
   transforms and 2× content/video scale.
2. Automatic Screen Saver / Lock Screen entry at 19:18:53 UTC: both playback
   clocks ran at rate 1 and advanced approximately 44.952 → 49.950 seconds over
   five seconds, retaining the corrected video transforms and context IDs.
3. Automatic display sleep and wake: the initial and settled wake callbacks
   retained scale 2. The user confirmed **full-screen and moving** before unlock.
4. Physical lid close for approximately 20 seconds, 19:24:05–19:24:25 UTC:
   suspended → active and wake callbacks all retained 1800 × 1169 at scale 2,
   with zero transport origin/anchor. The user again confirmed **full-screen
   and moving** before unlock. Subsequent quick lock/unlock transitions kept
   the same geometry and context.

Read-only live-layer diagnostics corroborate placement and playback but do not
replace visual observation. The automation tool could not capture the secure
Lock Screen; the visual results above are the user's observations. Password
requirements and the user's power/playback preferences were unchanged.

Installed executable SHA-256 values:

- Host: `d6427c0bc7d3415bc395c019bd4b38b30462f935e965635020eb7b933cea323d`
- Extension: `2d168d0ff20c5d2f23947db29e2125ecf7f02507b537d1b56f075c79fb75c594`

A computer restart with this particular build, ten repeated physical lid
cycles, external-display transitions, and the broader supported-OS matrix have
not been completed in this session. See [LOCKSCREEN_ACCEPTANCE.md](LOCKSCREEN_ACCEPTANCE.md)
for the remaining release acceptance scenarios.
