# Keira native wallpaper extension

This is the macOS 26+ private WallpaperAgent integration. It registers the
`com.apple.wallpaper` extension point and uses private WallpaperExtensionKit
remote-context types to render Keira pictures and muted, looping videos on the
desktop and Lock Screen. The extension presents a live Scene through the
provider's shared IOSurface. If the handoff fails, it uses the renderer’s
validated first frame when available, then the authored Scene preview.

From the repository root, build the extension with full Xcode and the macOS
26 SDK or later.

```sh
./NativeWallpaperExtension/script/build.sh Debug
```

The script signs with the first available Apple Development identity.
Use `KEIRA_SIGNING_IDENTITY` to choose a different identity or set it to
`-` for an ad hoc build. The Xcode project leaves the team unset.

`script/build_and_run.sh` places and signs the resulting extension inside
the independently signed `KeiraWallpaperProvider.app/Contents/Extensions`.
Distribution builds notarize and staple the provider separately, then package
it inside Keira before signing and notarizing the main app. Keira installs
the provider for the current user when publishing a wallpaper with Lock Screen
sync enabled. macOS still requires the user to select Keira in Wallpaper settings.

Local Apple Development signatures include `get-task-allow`,
matching Xcode's signed build output; omitting it causes WallpaperAgent to
register but skip the provider. Developer builds intentionally omit a secure
timestamp because Apple Development identities do not reliably receive one;
Developer ID/distribution signatures retain timestamping for Gatekeeper and
notarization. The live installer keeps the containing app at
`~/Library/Application Support/Keira/KeiraWallpaperProvider.app`, preserves a healthy same-path
PluginKit registration, and does not touch that container during host-only
updates. Run `./script/update_live.sh --restart-provider` once to migrate an active
installation from `/Applications`. The updater verifies the old bundle and waits
for the extension to exit before moving it. After migration, the same flag
requests a restart only when the staged extension has changed.
The app-side publisher is
`Sources/Keira/Services/NativeWallpaperExtensionPublisher.swift`.

The running extension atomically publishes schema-v2 `native-host-liveness.json` in its
container Documents directory. The schema includes the extension PID, an
ISO-8601 `updatedAt` timestamp, active context count and entry IDs, plus exact
immutable media filenames and provider session acknowledgements for ready
surfaces. It separately reports
`activeDesktopContextCount` and `activeNonPreviewEntryIDs`, and every Scene
acknowledgement includes `isPreview`, so a Settings preview cannot borrow another
entry's desktop liveness or authorize headless desktop routing.
App-side consumers reject implausibly future timestamps and PIDs that are no
longer alive; process identity is the authoritative freshness check.

This integration is private, fragile, and unsuitable for the Mac App Store.
Keira never force-restarts WallpaperAgent or writes its wallpaper store. After
the first publication, the user selects the single Keira tile once in macOS Wallpaper
Settings and enables Show as Screen Saver; macOS does not allow an ordinary
third-party app to perform that provider selection on the user's behalf. Both Settings catalogs expose one stable choice,
`com.keiraengine.keira.current`, backed by the validated active entry. Historical
media remains available for rollback. Later selections keep the provider and its hosted contexts alive, switching every
Keira surface in place. The public static-wallpaper and screen-saver paths
remain the safe fallback. Keira stages an exact full-quality still in both its
system cache and each native animated entry, but public `NSWorkspace`
synchronization runs only when Apple's static image provider already owns the
desktop. Calling it while Keira, Apple Aerials, or another animated provider is
selected would evict that provider. The extension uses the staged still during
startup, snapshot creation, or video decode failure without changing provider
ownership.

Each replacement receives an immutable `wallpaper.<generation>.<ext>` URL. The
publisher retains the previous source, thumbnail, metadata, and active selection
until every live non-preview context acknowledges that exact filename. Failed,
timed-out, canceled, or superseded publications restore the prior catalog and
selection before their uncommitted source is removed.

The main app owns catalog updates and removal. When WallpaperAgent requests
the Keira tile, the extension reads `active-selection.json` and the selected
UUID's `metadata.json` directly. It rejects links, nonregular files and JSON
larger than 64 KiB for the selection or 1 MiB for metadata. A stored descriptor
can still identify its own entry when the active selection is unavailable.
The extension leaves other generations, incomplete publications and any old
`library.json` cache untouched. It can read a legacy single movie in place.
Settings removal requests cannot delete media for the non-removable tile.

The main app publishes desktop occlusion alongside its independent desktop and
Lock Screen motion preferences. The extension combines loginwindow lock
notifications with WallpaperAgent presentation updates and never lets a stale
desktop `idle`/`suspended` update or desktop occlusion pause an active Lock Screen
surface. Manual and power-safety pauses continue to apply in both contexts.

Cold launch also reads presentation mode and activity from the initial creation
request, before preparing any renderer. The process does not need to have
received an earlier lock notification or wait for a later update. Each video
evaluates the current playback policy after its first frame is enqueued and
before reporting acquisition readiness, then checks again after installation
to catch events during asynchronous preparation. All video policy paths retain
per-display manual pauses. Settings previews cannot seed global lock state.
Run `./NativeWallpaperExtension/script/test_startup.sh` for the hermetic request,
policy and catalog checks. They exercise the paired Settings models, rollback,
incomplete publications and malformed entries in a temporary directory.

After a restart, this applies when macOS can load the user's wallpaper provider
and selected media. FileVault's earlier disk-unlock screen is outside the
extension's lifecycle; Keira does not render there or change disk security.
See [Apple's FileVault boot requirements](https://support.apple.com/guide/security/volume-encryption-with-filevault-sec4c6dc1b6e/web).

On macOS 27.3, WallpaperAgent expects an `NSNumber` in the
`isChoiceDownloadedWith:reply:` block. A scalar Boolean disconnects the
XPC session before the desktop can acquire its surface.

`WallpaperSnapshotXPC` must use its native `NSSecureCoding` implementation.
Changing the encoder's Objective-C class at runtime caused undecodable
snapshots (Cocoa error 4101). Keira validates the native encoder method,
secure-coding conformance and `rawValue` ivar bounds at startup.
Picture/video surfaces are isolated per WallpaperAgent surface. A live Scene
provider currently exports only one remote context, so simultaneous Scene
rendering on multiple displays/Spaces remains experimental. See
[`docs/SCENE_LOCKSCREEN_BRIDGE.md`](../docs/SCENE_LOCKSCREEN_BRIDGE.md).

The extension adapts [Phosphene](https://github.com/kageroumado/phosphene)
by kageroumado, including the native snapshot encoding fix in `edba741`.
The Xcode target bundles the [original MIT notice](PHOSPHENE-LICENSE) and
[Keira's MIT notice](../LICENSE) in the extension's `Contents/Resources`.
The build verifies both files byte for byte after signing.

Remote surfaces refresh their display-local bounds and backing scale on every
acquire, including same-wallpaper reuse after login or wake. Video and fallback
layers resize with those bounds so a startup-sized surface cannot remain clipped
to one corner after the display configuration settles. Geometry regression checks
run with `./NativeWallpaperExtension/script/test_geometry.sh`.

Lock Screen and wake presentation updates also reconcile geometry for the exact
WallpaperID, even when WallpaperAgent reuses its context without an acquire.
An explicit request destination takes priority; mode-only live updates use the
assigned display's current point size and backing scale. Preview surfaces never
inherit full-display geometry. `[geometry]` log entries record the before/after
frame and scale so Lock Screen recovery can be verified independently of the
host's desktop window.

Display-derived geometry obtains backing scale from the current display mode's
backing pixel dimensions divided by that same mode's logical dimensions. The
legacy `CGDisplayPixelsWide` value can equal the logical width on Retina displays;
dividing it by display bounds incorrectly changed 2x video layers to 1x during
wake, before a later XPC update restored 2x. Both wake and mode-only update paths
share the corrected calculation. Missing or inconsistent display-mode data leaves
the last valid geometry intact; an explicit XPC destination still takes priority.
The hermetic geometry checks cover the affected 1800×1169 / 3600×2338 mode,
repeated wake reconciliation, 1x displays, rotation, and unavailable modes. These
checks do not establish visible Lock Screen behavior after physical sleep.

Owned remote contexts have two layers: a stable content root retained by media
renderers and Scene presenters, and a replaceable outer presentation root.
The content root uses display-local coordinates and the standard centered CALayer
anchor. The outer transport root has point-sized viewport bounds, a zero anchor
and position, unit contents scale, and no clipping; the content root owns
clipping. WallpaperAgent enables `CALayerHost.resizesHostedContext`, so the
system can resize the exported root between Keira callbacks. A centered anchor
and zero position translate that root by half the viewport when resized, even
if Keira's model bounds were zero. An origin anchor keeps placement stable
during this host-driven resize, matching WallpaperExtensionKit's video root.
The transport root propagates bounds changes to the content, poster, video
and incoming Scene in the same transaction, even before the next XPC update.
The Scene recalculates its crop and placement while keeping the drawable at
the original IOSurface pixel size. This also covers the interval when a still
is visible while the first live frame is being prepared.

Correct public layer geometry alone is insufficient after wake: AVFoundation can
retain a stale video-container transform internally. After assigning viewport
frames and backing scales, Keira explicitly invalidates and completes layout on
the media layers with public `CALayer` methods. Presentation recovery repeats
that layout after publishing the replacement root into its remote context, so
the calculation uses the final hierarchy. This repairs an existing video layer
without changing private AVFoundation descendants or replacing its decoder.

Presentation recovery runs on acquisition, Lock Screen entry, suspended-to-active
updates, workspace/system wake, and completed display reconfiguration. History
belongs to each surface rather than an XPC connection. Missing update fields do
not manufacture activation transitions. XPC activation confirms wake when a
background extension misses the workspace notification. Recovery received during
startup stays pending and resumes when the surface becomes ready and hosted.

Each event burst permits a refresh at most every 250 ms and schedules one
cancellable refresh one second after the latest event. Release cancels recovery;
identity and revision checks reject callbacks for old/recreated surfaces. There
is no continuous timer or process restart. Refreshing the outer presentation root
keeps asynchronous renderer references valid and works for owned video, image,
and Scene surfaces. Preview and foreign contexts are excluded. A later explicit
XPC destination supersedes display-derived geometry; the settled refresh uses
that latest geometry. Process-wide observer registration is owned once and checks
CoreGraphics registration errors. `[presentation-recovery]` logs identify the
surface, context ID, geometry, scale, and triggering event.

The geometry/lifecycle tests run with Swift 6 complete concurrency checking and
cover repeated recovery, Retina/non-Retina changes, late content installation,
pending readiness, independent surfaces, callback storms, and stale revisions.
They do not establish correctness of the OS compositor. Before shipping a build,
complete the real-host acceptance checks in
[`Tests/LOCKSCREEN_ACCEPTANCE.md`](Tests/LOCKSCREEN_ACCEPTANCE.md).

Playback policy, clock, reader and pause-animation state share the renderer's
serial queue. Resume restores normal clock speed even when an interrupted
pause animation has not reached its paused flag; repeated hard sleep/wake
commands also supersede partial animations. Generation guards reject cancelled
animation/deep-pause timer callbacks. The hermetic AVFoundation regression
checks generate a temporary video and exercise the actual renderer and control
timebase, including interrupted ramps, concurrent policy updates, hard sleep,
first-frame policy, repeated fresh starts, and commands after release. Deferred
loop and error callbacks carry the reader identity and check that playback is
still running, so callbacks queued before shutdown or decoder replacement
cannot restart a cancelled reader. The regression harness also replays a queued
loop continuation after release. Run the checks with
`./NativeWallpaperExtension/script/test_video_renderer.sh`; the full project
check includes them.

Video layers use AVFoundation's default compositing behavior. Acquisition
waits for the first enqueued frame. Test compositor changes with the
production `VideoRenderer`, compressed video and a resizing hosted context.
An uncompressed sample alone does not exercise that path.
