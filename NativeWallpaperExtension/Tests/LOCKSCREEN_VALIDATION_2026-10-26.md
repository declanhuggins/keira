# Lock Screen geometry validation — 2026-10-26

Environment: macOS 27.2 (26B123), built-in Retina display, destination
1800 × 1169 points at 2× backing scale.

## Finding and correction

The previous zero-bounds transport root retained a centered anchor and zero
position. WallpaperExtensionKit's host enables `resizesHostedContext` and uses
an origin anchor. Its video root likewise uses point-sized bounds and an origin
anchor. A host resize of Keira's previous exported root therefore did not
preserve its frame origin. The regression that changes only the root bounds
failed before the correction with `Host resize translated the wallpaper by
half the viewport` and passed afterward.

The exported root now uses viewport-sized bounds, a zero anchor and position,
and unit contents scale. The existing stable content root and renderer survive
recovery. This proves the geometry invariant; it does not alone establish the
OS compositor's behavior in every Lock Screen transition.

The private video-compositing override was also removed. A live diagnostic
toggle restored full-screen presentation, but restoring the original setting
stayed full-screen too. That experiment is evidence of a compositor reset,
not proof that disabling the setting alone prevents recurrence.

## Completed checks

- Full project check: 675 Swift tests, desktop companion and portable iOS
  tests, native geometry and real AVFoundation playback regressions, all 46
  Scene renderer tests, signed app/extension packaging checks, and iOS build.
- Production `VideoRenderer` fixture using generated compressed H.264 and
  Apple's origin-anchored, resizing `CALayerHost`: visually full coverage and
  motion after 100 recoveries; pause and resume restored rates 0 and 1.
- Release build, safe live update, restored original immutable movie, strict
  signature verification, and installed-versus-built executable comparison.
- Fresh extension PID 9658 reported viewport-sized transport bounds with
  `transportPosition=(0,0)` and `transportAnchor=(0,0)` on acquire and settle.

Installed normalized executable SHA-256:
`59f10f3c522c5a7ccb352abf08c0fc6b51f93e6acd9417677d2780340809a532`.

## Real-host acceptance

The user confirmed "Full-screen and moving every time" after the requested
post-install lid-close/reopen checks. Extension PID 9658 remained running.
Logs from 2026-10-27 02:06:13–02:06:35 UTC show repeated Lock Screen entry and
suspended-to-active updates retaining context 2594805160, viewport-sized
transport bounds, and zero transport position and anchor. This corroborates
the lifecycle handling; the visual coverage and motion result comes from the
user's observation.

Cold boot, the full ten-cycle acceptance run, and the broader supported-OS/display matrix in
[LOCKSCREEN_ACCEPTANCE.md](LOCKSCREEN_ACCEPTANCE.md) remain unverified by this
session. Logs and fixture success must not be substituted for those checks.

## Restart-path follow-up

The startup audit found that `acquire` ignored presentation mode and activity
carried by WallpaperCreationRequest. A new process could miss the earlier lock
notification and apply persisted desktop pause state until a later update.
Creation and update now share bounded request decoding; live creation seeds
state before asynchronous renderer creation, while previews cannot seed it.
Video startup evaluates the current policy after the first sample and before
success is returned, with an identity-checked installation recheck. The shared
policy evaluator preserves manual pauses for individual displays on all paths.

Repeated fresh-start regression tests also exposed an AVAssetReader exception:
a queued loop continuation could run after teardown and try to start a cancelled
reader. Feed, loop and recovery callbacks now validate running state and reader
identity. The harness replays an EOF continuation after stop deterministically.

The updated full project check passed, including 675 Swift tests, 44 Companion
tests, portable iOS core tests, native startup/geometry/video tests, 46 renderer
tests, signed packaging checks and the iOS build. The video harness checks 12
fresh starts with alternating manual pause states and asserts the expected
clock rate inside the first-frame success callback. These tests establish
request handling and readiness ordering, not a real boot or compositor result.

FileVault is enabled on the test Mac. Its pre-boot disk-unlock prompt cannot
load the user's wallpaper extension/media; restart acceptance applies to the
macOS Lock Screen after disk unlock. An actual restart of this follow-up build
remains pending user validation.

The Release update was installed through `script/update_live.sh --release`
after both old contexts completed their teardown grace and the idle provider
exited. Host PID 14781 and extension PID 14821 started from `/Applications`.
Strict signatures passed for the host, provider container and extension.
The installed extension's normalized executable matches the built Release:
`5deca8ffea2dd00cce469bcb98d636bfec0ffec9803eb8c5da1e695bcd453c86`.

At 2026-10-27 02:26:22 UTC, actual creation decoding reported `mode=default`
and `activity=active`. Both startup policies were `paused`, correctly matching
the persisted `pauseWhenOccluded=true` and `desktopOccluded=true` preferences;
manual pause and Lock Screen pause were false. Live context 2531074071 reported
1800 × 1169 point transport bounds at content scale 2, position (0,0), and
anchor (0,0), including the settled recovery. Its hosted media receipt confirms
the original immutable movie `wallpaper.F80C14E1-4530-4D32-9F38-92421E8C6927.mov`.
This is a fresh provider-process check, not a computer restart or visual Lock
Screen acceptance result.

## User restart result and separate desktop-quality follow-up

The user subsequently restarted and confirmed the initial Lock Screen was
full-resolution, moving, and correctly positioned; returning to the Lock Screen
after sign-in also remained sharp and animated. Fresh extension PID 756 logged
startup at 2026-10-27 02:28:59 UTC, viewport 1800 × 1169 at 2×, full startup
policy, and normal lock/unlock transitions at 02:29:23–02:29:25 UTC.

The reported desktop blur is a separate main-app renderer issue: its wallpaper
window displayed Apple's 214 × 130 catalog preview. That image matches the
provided screenshot and the live Keira window captured during diagnosis. The
native extension's selected movie and full-quality fallback are 3840 × 2160.
The desktop player could keep its preview when startup policy paused playback
before AVPlayer displayed its first frame. The main-app correction prepares a
native-resolution poster independently of pause and prefers the existing local
Aerial movie at restoration. The working native geometry is unchanged.

The desktop correction passed the full project check: 685 Swift tests, 44
Companion tests, 42 portable iOS tests, native geometry/startup/video tests,
all 46 Scene renderer tests, signed bundle checks, and the iOS build. New tests
exercise an actual generated H.264 poster at source resolution, paused startup,
late completion after release/deadline, and read-only cache resolution with
missing, untrusted, and symlinked inputs.

`script/update_live.sh --release` completed successfully. Main host PID 7697
replaced PID 815 through normal shutdown; native provider PID 756 and its
immutable movie remained live and unchanged. Strict signature verification of
the installed host passed. Installed host executable SHA-256:
`42160ac6defa901aad1dc8218fa2c0673d6551ef7f018ea6d3bc31bc42a84986`.

A direct capture of Keira's desktop window after relaunch showed detailed
terrain, clouds, and coastline replacing the enlarged blurry preview. The new
host held the existing local Aerial movie open, and desktop occlusion pause
remained enabled. This verifies the visible result after a fresh app launch;
another computer restart with the desktop-quality update has not been performed.
