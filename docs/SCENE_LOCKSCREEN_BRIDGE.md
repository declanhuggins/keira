# Keira native Lock Screen bridge

Keira has two secure-screen paths. The public `Keira.saver` path works on
macOS 14 and later. On macOS 26 and later, a bundled `com.apple.wallpaper`
ExtensionKit extension can also supply content directly to WallpaperAgent,
including the Lock Screen presentation mode.

The second path uses Apple's private `WallpaperExtensionKit`, private wallpaper
XPC types, and the implementation-owned
`~/Library/Application Support/com.apple.wallpaper/Store/Index.plist` format.
It is deliberately isolated under `NativeWallpaperExtension/`. It is not an
App Store-compatible API, may stop working after any macOS update, and must
always fail back to the supported screen saver and static desktop-image paths.

## Automatic playback recovery

The host reconciles session state on launch and during existing playback polls
to catch missed lock transitions. A windowless native Scene remains under host
playback policy when the renderer loses app focus. During lock, Keira reasserts
the current playback intent after the transition settles and checks the exact
entry, token and provider PID. Missing acknowledgements trigger up to four
wake requests with increasing delays. Unlock, pause and sleep cancel recovery.
These checks never change the user's provider selection.

## What is implemented

| Project | macOS 14+ public saver | macOS 26+ private extension |
| --- | --- | --- |
| Picture | Native still | Native WallpaperAgent surface |
| Video | Muted, looping AVFoundation video | Native WallpaperAgent surface, muted and looping |
| Scene | Latest full-resolution rendered frame when available; validated preview otherwise | Live extension-owned Scene surface when the renderer exports one; latest rendered frame otherwise |
| Web | Full-resolution local WebKit snapshot when available; validated preview otherwise | Full-resolution local WebKit snapshot |

The app publishes validated media and metadata into the extension container.
The extension is signed and embedded inside the stable
`~/Library/Application Support/Keira/KeiraWallpaperProvider.app`; Keira registers that containing app with Launch
Services and `pluginkit` only when the extension is missing, registered at a
legacy path, or explicitly repaired. Every publication
uses a new immutable media filename. The previous source, thumbnail, metadata,
and active selection remain a rollback transaction until every live desktop
context acknowledges that exact filename; a timeout, cancellation, or decoder
failure restores the last-known-good catalog before removing the failed source.
macOS requires the user to choose a third-party wallpaper
provider once: after the first Keira publication, the app exposes an **Open
Wallpaper Settings** repair action that republishes the active entry,
re-registers the provider, and refreshes System Settings' cached catalog. The
user then chooses the single **Keira** tile and enables
**Show as Screen Saver**. A distributable app
cannot grant itself Apple's restricted wallpaper entitlement, so Keira does not
claim success from entitlement-gated manager calls or mutate `Index.plist`
behind WallpaperAgent. Later Keira selections are delivered to the already
hosted extension and applied to every hosted desktop, Space, preview, and Lock
Screen surface without restarting the agent or rewriting system records.
Framing changes update the active entry in place. During a drag the host
coalesces pending slider samples and sends the latest position without a catalog
rescan. Extensions declaring `KeiraAbsoluteSceneFraming` reset the previous
layer transform before laying out the next frame. This keeps repeated positions
stable. When WallpaperAgent retains an older extension across a host update,
the host sets `KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS=1` for native Scene sessions.
The helper then applies nonidentity pan, zoom and flip while copying into the
existing IOSurface. The extension receives neutral geometry and still handles
color adjustments. Untransformed frames retain the direct Metal copy.

The extension keeps the previous Scene drawable or poster visible until
the replacement's first Metal copy completes. Video startup belongs to a
specific display slot and request. Installing a Scene invalidates pending
decoder callbacks, so a late video cannot replace the Scene or tear down its
surface. A new native session requires a
live desktop receipt for that entry. Without one, the ordinary desktop renderer
can start before the post-apply publication.

Forced graphics-client teardown can panic affected AGX drivers, so Keira never
force-restarts WallpaperAgent.

Once the Keira Desktop choice is present in macOS's current/root wallpaper
record, setup remains complete across app updates, computer restarts, and
WallpaperAgent relaunches. WallpaperAgent may recreate the extension process
later than Keira's startup restore; that temporary lack of a live receipt is
automatic host reacquisition, not a reason to repeat the tile selection.
The live updater replaces only the visible Keira host during ordinary app
updates. It leaves the provider's signed containing app and PluginKit record
untouched, then verifies the exact provider PID remains alive after Keira
relaunches. A changed provider payload is retained as a pending signed update
while the old provider is active. Once it exits naturally, a later update run
installs the provider and verifies its canonical registration. The next launch
consumes the update marker after checking registration and requesting an
in-place catalog and selection refresh if the selected provider has no live
surface. A provider that starts later reads the committed catalog on launch.
There is no acquisition deadline for retaining the user's selection. Keira
never restarts WallpaperAgent or force-registers a healthy path on launch.
Provider implementations must keep the live receipt/catalog contract
backward-compatible and load or externalize any version-specific resources
before reporting ready.

Catalog registration or a persisted provider choice is not considered live
publication success. Keira requires a current extension process to report a
non-preview context for the exact active entry, with video contexts becoming
ready only after a real first sample has been decoded and enqueued. Schema-v2
liveness names non-preview entry IDs separately so a Settings preview cannot
borrow another entry's desktop liveness. It also names the immutable media file
actually decoded by each ready context, preventing an old generation with the
same deterministic entry ID from satisfying a new publication. Invalidated contexts stop contributing
immediately even though their resources are retained briefly for a safe
re-acquire. Readiness additionally requires one coherent current Desktop/Idle
Keira pair; stale records and split choices cannot satisfy it.
Immutable publications are reconciled while the provider is dormant: the
current generation and at most one rollback generation survive. A live exact
acknowledgement reduces the entry to the current generation. Startup applies
the same bounded retention across every valid publisher-owned catalog entry,
so wallpapers that have not been selected recently cannot accumulate old
immutable copies indefinitely.

The public static image and every animated provider are mutually exclusive owners of
the macOS Desktop. `NSWorkspace.setDesktopImageURL` selects Apple's image
provider and therefore cannot update a fallback behind Keira, Apple Aerials, or
another animated provider without evicting it. Keira always atomically stages
the new full-quality still first. If Apple's static image provider already owns
the desktop, the app selects that still as the immediate transition image and
then publishes the animation. If an animated provider owns the desktop, Keira
keeps it visible, publishes the staged still into the native entry, and switches
content only after the new live media has produced its first frame. Image projects retain their original source resolution,
video projects use a native-resolution decoded frame, and an AVFoundation-
unsupported video uses its validated full-quality representative image or
authored preview instead of publishing a black surface. Every bundled Scene
renderer exports its GPU-completed first frame independently of native-provider
activation; native sessions can additionally refresh it from the final
display-sized IOSurface. Web projects use a bounded WebKit snapshot rather than
a library-card thumbnail. Per-display physical-pixel composition gives the
fallback the same Fill/Fit/Stretch/Center crop as the live presentation on
Retina displays. Keira bounds its managed snapshot cache by count and byte size
while protecting the current desktop and the stable `backup-current` output.
The native extension independently decodes the entry's full-quality fallback
during transition, snapshot creation, or media startup failure, so no static
provider switch is needed behind live animation.

Desktop and Idle are separate selections in WallpaperAgent's store. The public
static-image API changes Desktop only; it must never be described as proof that
the Lock Screen recovered. Keira inspects the current/root Idle records
independently. Either saved choice is enough to avoid a repeat setup prompt
while the provider is dormant. When the store is unavailable at login, Keira
defers the setup decision. Only a coherent pair with a matching live receipt
establishes native readiness.

Apple Aerial catalog projects are a special trusted remote source. Desktop
AVFoundation playback may stream the catalog's 4K movie, but the extension and
public screen saver receive a regular local file: Keira reuses macOS's existing
Aerial download when present or fetches the exact allowlisted Apple URL into a
bounded cache when selected. Catalog discovery remains offline. An unchanged
movie reuses its committed immutable extension generation across Keira rebuilds
instead of copying and replacing hundreds of megabytes on every launch.

Startup restoration also preserves the current macOS wallpaper-provider choice.
It republishes Keira's active native entry and screen-saver handoff, but only an
explicit apply or integration-setting change may invoke the public
`NSWorkspace` image fallback. This prevents a relaunch from replacing an
already-selected animated provider with Keira's still backup.
Every app launch performs a read-only PluginKit path check first. A healthy
provider is not re-registered, because doing so makes WallpaperAgent publish a
remove/add transition and can disconnect an active desktop context. The app
also refreshes an
already-installed `Keira.saver` only when its bundled bytes changed, preserving
both integration paths across ordinary updates and restarts.

Playback policy treats desktop occlusion and secure-screen presentation as
separate states. Keira publishes the current visible-application result to the
extension for native desktop video surfaces, but both the host and extension
ignore that result while the Lock Screen is active. A suspended or idle desktop
WallpaperAgent context likewise cannot pause a live secure-screen surface;
manual pause, display/system sleep, and thermal or battery safety limits remain
authoritative.

## Live Scene path

Before `KeiraSceneRenderer` launches, Keira writes a request containing a random
session token into the selected extension entry. The bundled renderer renders
each completed Metal frame into a shared IOSurface and atomically publishes a
descriptor containing the matching token, provider PID, context ID, and surface
ID. The extension accepts only a small regular file inside its own container,
requires the request/session tokens to match, verifies that the reported
provider PID is still alive, imports the surface, and displays it through an
extension-owned `CAMetalLayer` hosted by its `CAContext`. The extension submits
a display-linked Metal present for every frame. A one-time
`CALayer.contents = surface` assignment does not reliably invalidate later
provider writes and can otherwise reveal fresh pixels only where unrelated
window movement damages the desktop.

The request/token rotation happens for every renderer process launch, not only
when an entry is first selected. This is required because Keira, its renderer,
and the wallpaper extension can restart independently; reusing an existing
entry must never leave WallpaperAgent attached to a descriptor containing a
dead provider PID or stale IOSurface.

Both providers can publish a live IOSurface. The Swift helper checks the
managed entry UUID, exact display suffix and matching request token before
publishing the first complete frame. It uses the surface ID as the nonzero
v1 context key. Only the extension owns the Core Animation tree shown by
WallpaperAgent. A failed attachment still triggers the host's bounded desktop
fallback. Physical Lock Screen playback requires separate acceptance testing.

The entry token correlates a local request with its provider. It does not
protect globally addressable surface IDs from other local processes.

## Multi-display and Spaces limitation

Picture and video entries create a distinct extension-owned `CAContext` for
each WallpaperAgent surface, so a Settings preview, Space, second display, or
Lock Screen does not steal the desktop's context.

For one Scene assigned across multiple displays, the primary provider uses
the existing `scene-request.json` and `scene-session.json` files. Secondary
providers use `scene-request-<UUID>.json` and `scene-session-<UUID>.json`
within the same entry. Each display receives its own token, PID and IOSurface.
The extension resolves the CoreGraphics display UUID on acquisition and
selection refresh, falling back to the primary session when needed. A provider
whose exact token is never acknowledged falls back to desktop-window playback.

The host receipt includes a live Scene only after the extension completes a
Metal copy. Pausing retains the last drawable and resuming requests a fresh
copy. The existing validated still remains available when a surface is absent.
Spanning stays on the desktop window path. Independent lock-screen content
selection per monitor and physical multi-display sleep/wake behavior are still
unverified.

## Build and operational requirements

- macOS 26 or later for the private extension path;
- full Xcode with the macOS 26 SDK or later to build the `.appex`;
- a consistently signed containing app and extension for distribution;
- the bundled `KeiraSceneRenderer.app` for live Scene handoff; and
- runtime verification on every macOS release Keira claims to support.

`./script/build_and_run.sh` builds, validates, signs, and embeds the extension
when the required SDK is available. `NativeWallpaperExtension/script/build.sh`
builds it directly. Removing the extension or encountering a private API/store
failure does not disable `Keira.saver` or public system-image synchronization.

## Attribution

The [licensing guide](../LICENSING.md) records the extension's MIT
attribution. The private remote-context contract can change between releases.
