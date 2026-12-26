# Architecture

Keira is split into six boundaries so the desktop host and mobile companion
remain useful while Scene compatibility evolves independently.

1. **Library ingestion** locates Steam libraries, parses Valve KeyValues manifests, watches Workshop folders, and reads `project.json` without executing wallpaper code.
2. **Compatibility classification** validates the entry file, blocks path traversal, identifies the wallpaper type, and exposes user properties to the UI.
3. **Desktop host** owns borderless AppKit wallpaper surfaces for Image, Video, and Web projects. Layout can use stable content per display, clone independent renderers, span one coherent surface across the union of connected displays, or target only the primary display. Named profiles snapshot the layout, default wallpaper or playlist, and all stable CoreGraphics display-UUID assignments. Assignments survive reconnects, and topology changes transactionally rebuild only the currently connected display set. Scene rendering uses one isolated provider process per assigned stable display UUID.
4. **Acquisition** is source-specific. iOS standalone Discover validates public
   Steam metadata and can atomically install a public preview as a still. Complete
   projects use a Steam Guard authorized helper on macOS, the user's normal
   Steam client in Windows-download mode or a credential-free companion beside an official
   macOS/Windows Steam installation. The native Mac host renders the requested
   original project on a portrait iPhone canvas on demand for every supported
   type; catalog previews are never promoted into prepared wallpaper media.
   While Wallpaper Studio is open, the paired Mac can separately render an
   uncropped desktop-sized frame so iOS can choose a portrait crop before final
   export instead of being confined to that installed portrait rendition.
5. **Renderers** are isolated by type. AVFoundation handles video, WKWebView handles local web projects, AppKit handles images, and the bundled `KeiraSceneRenderer.app` helper handles experimental Scene playback outside the Swift UI process.
6. **Mobile app** owns standalone discovery, a composite iOS-local library,
   bounded still installation and optional selective desktop transfer,
   image/video/local-Web playback, Scene artwork, Vision depth interaction,
   PhotoKit exports, and App Intents. It never links or embeds the desktop Scene
   renderer and does not claim to be an iOS system wallpaper provider.

Library ingestion also has a read-only macOS catalog adapter. It discovers
regular, non-symlinked Apple image and video assets installed under the system
Desktop Pictures, MobileAsset, and idle-assets directories. It also reads the
signed system Aerial extension's catalog and local previews. The adapter parses
`.madesktop` descriptors plus the system DesktopPicture MobileAsset catalog, so
Pictures that have not yet been downloaded remain visible with their bundled
thumbnail. Selecting one downloads only its allowlisted Apple ZIP, extracts it
in a bounded private staging directory, rejects links and unexpected nodes, and
commits the largest validated full-resolution image to Keira's cache. It does
not catalogue built-in `com.apple.screensaver` ExtensionKit bundles because
Apple exposes no public API for hosting those procedural extensions as
third-party desktop wallpapers. Generic executable Application wallpapers
remain outside this process boundary.

The Apple catalog retains original names and skips title translation, even when a
Workshop project with the same title has a cached translation. Dynamic pictures
use the desktop HEIC metadata (`apr`, `h24`, or `solar`). The Image renderer
selects the current frame at startup and replaces it in place when the user
changes the per-picture appearance, the system theme changes, or the clock
advances. Solar directions map to an approximate local day with sunrise at
06:00 and sunset at 18:00. No location access is required. Other HEIC files
keep their primary image. While the host is running, the same frame selection
drives cached full-resolution stills for system integration, including when
the native provider owns the desktop. The provider and saver receive a still
and do not advance the schedule independently.

Aerial entries stay
on the existing Video path and may stream only from the explicitly allowlisted
`https://sylvan.apple.com` media endpoint when the user plays one; arbitrary
remote video URLs remain blocked. When animated Lock Screen or screen-saver
integration needs a regular file, Keira first reuses Apple's installed Aerial
movie or downloads the catalog's full 4K movie into a bounded Keira cache. The
native extension then receives that complete local video rather than the small
catalog preview. Local Apple assets are never modified, and merely scanning the
catalog performs no network request.

Default desktop Aerial selection and restoration first look for a validated existing
system or Keira-cached movie without downloading or creating cache directories.
Only a cache miss falls back to the original URL and the existing streaming
permission check. The desktop video renderer independently prepares a bounded,
source-resolution poster while AVPlayer loads, including when playback starts
paused. Pausing does not cancel this still-frame preparation; first-frame
readiness, release, or its deadline cancels it and rejects late results. Thus a
small catalog preview cannot remain the desktop solely because motion is paused.
Explicit per-display assignments use the same poster preparation but currently
retain their original source URL rather than performing this cache lookup.

Automatic startup restoration deliberately does not call
`NSWorkspace.setDesktopImageURL`. It restores Keira's renderer, screen-saver
handoff, and native-provider publication without replacing a healthy macOS
wallpaper choice already serving as the user's fallback. Every apply atomically stages a
full-quality still in Keira's cache and native catalog. Explicit applies may
select that still through `NSWorkspace` only when macOS already uses Apple's
static image provider. Keira rechecks ownership after composing each display's
image, immediately before calling AppKit. An unavailable store, unresolved
display, live Keira context, or selected animated provider blocks the switch.
The staged still remains available to the native provider during acquisition.
The private extension is nested and signed inside the stable
`~/Library/Application Support/Keira/KeiraWallpaperProvider.app`, separate from the frequently
updated `/Applications/Keira.app`. Launch maintenance validates that provider
host and queries PluginKit; it registers only a missing, obsolete-path, or
explicit-repair case. Existing public screen-saver installations are
similarly refreshed only when shipped bytes change. Integration status reads the current/root Idle choice from the macOS
Wallpaper Store on current systems, with the legacy screen-saver preference
retained only as a fallback. A native Keira Desktop paired with the public
`Keira.saver` Idle provider is a healthy mixed configuration, not a lost
registration. The persisted current/root Keira Desktop choice is also durable
proof that the one-time wallpaper-provider selection was completed: a missing
live extension receipt during boot, login, or a WallpaperAgent restart is a
host-reacquisition state and never prompts the user to select Keira again.
Ordinary in-app maintenance preserves an existing canonical PluginKit
registration because registering an already-selected healthy path disconnects
the live context. Host-only updates do not modify the provider host at all and
verify that the exact provider PID survives Keira's normal quit and relaunch.
The updater fingerprints the unsigned provider payload; changed provider bytes
are retained as a pending signed bundle while the provider is active, then
installed and registered after it becomes naturally dormant. When installation
or registration changes, the updater leaves a one-shot marker. The app verifies
registration and refreshes the catalog and selection in place for a selected
provider awaiting acquisition. It then clears the marker. WallpaperAgent can
start the extension later and read the same durable selection. Only an explicit
repair request forces registration of an already canonical path.
Provider code must keep its live receipt/catalog contract backward-compatible
and must not depend on version-specific bundle resources after reporting ready.

## Workspace window chrome

Library and Settings retain AppKit-owned close, minimize, and zoom/full-screen
buttons. Settings is a single SwiftUI `Window` opened by the Settings command
or workspace shortcuts. Its content sets the minimum size. AppKit manages the
window controls without a resize installer on every update.
The bundle build explicitly records the active macOS SDK in the
executable's `LC_BUILD_VERSION`, separately from the macOS 26 deployment target.
This lets AppKit select modern system styling on macOS 27; stamping the SDK as
14 instead makes the system choose compatibility chrome.
The expanded library uses native toolbar items for sorting, playback actions,
pane controls and search. Open Settings from the Keira menu (⌘,) or Quick
Settings in the menu bar extra. Scene focus routes Find to the active window.
Titlebar accessories track the sidebar edge, host the shared backdrop and
provide compact navigation. They must
never replace, reparent, restyle, or retarget the standard window buttons. Closing a workspace leaves the menu-bar app and wallpaper
runtime running. Window resizing, compact/full restoration, and Settings resize
constraints remain owned by their existing window controllers.

Sidebar and inspector toggles drive the divider and titlebar from the same
display link. During a slide the Library keeps the wider column count and
interpolates the layout width for its flexible tracks. The scroll area stays
full height and card titles and badges stay at their normal point sizes.
Manual divider drags reflow the grid directly. Compact mode clips the same split view to its
inspector, preserving its preview, scroll position and controls. Offscreen
panes leave keyboard navigation while compact. Windowed and fullscreen search
reserve the focus ring inside the accessory. The native toolbar budgets for
the title slot even after it fades, moves whole groups into View Actions and
sizes the editor from the live split boundary. Search
refreshes the window's key view loop before requesting focus after a toolbar
change. The grid scrolls under the toolbar so the existing diffuse material
can sample the artwork. In fullscreen the source list softens rows just below
the detached toolbar, which otherwise obscures the top of the list.

## Discover recommendations

The macOS Discover loader reads the fixed HTTPS endpoint
`www.wallpaperengineapi.com/api/explore/v1` in a separate ephemeral session
without cookies, credentials or redirects. No Steam key or user filters are
sent to this endpoint. Responses are capped at 512 KiB. The parser accepts
bounded lists of numeric Steam IDs and keyword filters. Steam resolves all
artwork and metadata for app 431960. Creator covers must match the requested
author. The same age checks apply to feed results and ordinary Workshop results.
The app keeps the last successful feed in memory and uses a local topic
schedule on first-load failure. Seasonal IDs and historical yearly covers are
desktop definitions outside the public feed. Future yearly cards use date
ranges and a qualifying Steam result for the cover.

The Sets page and Discover shelf interleave desktop and Explore picks with
the first page of community sets. The current season leads during its date
window. The remaining picks rotate daily, with annual queries in descending
order and community sets in Steam rank order. The mixed shelf and its cursor
are reused for two minutes. Explicit rankings skip the mix.

Guest and Steam modes share a public listing client. It requests Steam
Community's Wallpaper Engine browse page over HTTPS without a Web API key,
browser cookies or redirects. It parses the bounded JSON snapshot in
the page without executing scripts, checks the app, page, file types and tags,
and applies the same rating checks as keyed results. Search terms and filters
go directly to Steam. Public pages use numeric pagination. Both listing routes
reuse up to eight recent first pages for two minutes, cleared on mode changes.
Public annual queries check that Steam applied the requested date range and
that each result was published during the requested year.

For a known developer set with no rating, a local shortcut can show the
built-in title and a separately verified Everyone-rated wallpaper cover.
The parent artwork and description stay hidden in restricted mode. For the
five seasonal sets and Tim's Audio Visualizers, Steam can omit the parent
from its API while still listing members on the public collection page.
On opening one of these six sets, Keira can read up to 1 MiB from its fixed
Steam Community page without credentials or redirects. It checks the author,
app and collection and extracts only ordered member IDs. Steam resolves each
member separately and ordinary visibility and rating checks still apply.

If the public listing format is unavailable, Discover combines built-in
developer sets and calendar cover IDs with optional Explore recommendations.
It queries Steam's public
`ISteamRemoteStorage/GetCollectionDetails` and `GetPublishedFileDetails`
directly. Membership supplies IDs and order only. Steam must confirm app
431960 and visibility for each displayed file. The featured grid resolves up
to 400 unique IDs in batches of 100 with at most four concurrent requests.
A separately opened set supports up to 10,000 members. The catalog stays in
memory for six hours. Fallback search and filters run locally. Pasted
Workshop links contribute only their numeric IDs to public metadata requests.

Steam mode opens Steam Community in an isolated persistent WebKit store.
Only Steam HTTPS destinations can navigate the main frame. A redirect from
Steam's own profile shortcut confirms the browser session for UI routing.
Steam handles account credentials and subscription requests. The inspector
embeds the original Workshop control on the canonical item page. A WebKit
content rule blocks gallery media, fonts and stylesheets in this small view.
An isolated script verifies the item and app IDs and observes the control for
a user click followed by the matching state change. The only messages are
control states. The host never reads login cookies or submits browser forms.
Dependency prompts and unrecognized controls use the full in-app sheet. Sign Out
clears that store. Guest pauses the browser, local downloads and Web API key
use, including background subscription requests. Switching back restores the
chosen connection. Existing Keychain users default to API Key mode.

## Local Workshop downloads on macOS

With explicit confirmation, Keira downloads SteamRE's architecture-specific
DepotDownloader 3.4.0 release directly from GitHub. It pins SHA-256 for the
archive and executable, checks the executable on every launch and retains the
license in Application Support/Keira/Tools. The helper is separate from the app.
Setup requests a Steam Guard scan and checks the account's app 431960
manifest access twice, first with the scan and then with the helper's saved
session. Only setup can request a QR code. For transfers Keira passes the
account name, remembered-login flag and canonical file ID. The helper owns
its session files in a private per-connection directory under WorkshopLogin.
Keira records the account name and directory UUID in preferences. It does
not read tokens, pass passwords, or log the helper output. Disconnect deletes
the helper session separately from Steam Community sign-out.

The helper runs under sandbox-exec with writes limited to the private job
and session directories, runtime mutex paths and /dev/null. There is no
unrestricted fallback. Only one helper job can run at a time.
Only successfully completed transfers with a matching supported project type,
ID and local entry file move into ImportedWallpapers. The host rejects links,
special files, oversized trees and existing destinations, strips helper metadata
and refreshes the library. Cancel and error paths discard staging.

## Subscription acquisition

Discover hands confirmed subscriptions and explicit downloads to
`WorkshopAcquisition`. It tracks the latest request independently of the
inspector so a Library refresh can replace the inspector without cancelling
playback. With Steam running and the Windows app installed, the host checks
the requested project's directory and Steam's completion manifest once per
second for up to three minutes. Otherwise it offers the local transfer path.
Both paths refresh the Library and recheck the ID, kind, visibility and
playability before using the existing apply-on-selection path. A subsequent
apply, Stop or disabling Instant cancels pending automatic playback. A new
request or unsubscribing cancels the previous completion watch.

The local path keeps Steam as the source of truth. Discover users may explicitly supply their own Steam Web API key, stored in Keychain, to search the full catalog and send one-item requests through Steam's undocumented user subscribe/unsubscribe endpoints. Keira sends the key only in an HTTPS header to `api.steampowered.com`, keeps Steam passwords and browser cookies out of the native client, and retains the Workshop page as the supported fallback. A user opens Steam's built-in console, temporarily selects the Windows content platform, and asks Steam to install and validate app 431960 so the macOS client will download subscribed content. Keira never loads Steamworks or claims another App ID; it scans only completed files that Steam writes normally.

Only Debug builds of the macOS app include the Network.framework companion
host. Release builds omit the listener, controller, pairing settings and Bonjour
declaration. They leave existing development preferences and tokens untouched.
When enabled in a Debug build, the host
starts and stops with Keira, stores its long-lived bearer token in the
device-only Keychain, advertises `_keira._tcp` without secret TXT data, and
renders a versioned pairing QR code in Settings. Its catalog is built from the
already parsed Keira library through descriptor-relative, no-follow traversal;
concurrent refreshes are coalesced behind a short snapshot TTL. iOS stages a
complete item, revalidates its snapshot, and atomically replaces the previous
copy. Missing remote items are retained in protocol v1 instead of being
destructively deleted. The dependency-free Node companion implements the same
bounded HTTP/file contract as a Windows bridge and testable portable fallback;
it is not a separately launched macOS product requirement.

iOS may also submit one numeric Workshop ID to `POST /v1/requests`. Both hosts
persist that handoff privately and report when the item appears in a completed
catalog. The native macOS host may additionally use the API key the Mac user
already saved in Keychain: it first validates public item details against app
ID `431960`, then best-effort asks Steam's undocumented endpoint to subscribe.
Queue persistence and the HTTP response do not depend on that call succeeding.
The Node bridge records only the handoff. Steam still owns authorization and
downloading, and the canonical Workshop page remains available. See the exact
[pairing contract](COMPANION_PAIRING.md) and [iOS companion
architecture](IOS_COMPANION.md).

The native host maps authenticated mobile work to one evolving macOS
Notification Center thread per Workshop item. It reports request receipt only
after protocol validation, reports rendering only after the project is found in
the Mac library, then reports Steam waiting, 25-percent transfer milestones,
completion, or failure. Repeated byte callbacks cannot emit duplicate completion
alerts. Settings → iPhone & iPad exposes authorization state, an enable action,
and a test notification so a denied system permission is visible rather than a
silent delivery failure.

The native Mac host also implements authenticated
`POST /v1/renditions/preview`. It returns one freshly rendered, uncropped JPEG
bounded to 4096 pixels and 12 MiB for the iOS crop editor. This optional v1
capability is not added to the durable catalog, and older/portable hosts may
return 404; iOS then labels and uses the already-installed portrait fallback.

## Scene runtime seam

The `WallpaperRenderer` boundary distinguishes unavailable, starting, ready, failed, paused, and released Scene states. Playback uses the source-built helper process embedded in Keira and loads the original package selected by `project.json` directly. Extraction remains only an inspection feature.

The implemented local protocol v1 works as follows:

1. Keira locates its bundled helper carrying the protocol marker and locates user-owned shared assets from the Steam installation. A deliberate `KEIRA_ALLOW_EXTERNAL_SCENE_RUNTIME=1` development override can substitute another compatible build.
2. Keira validates the regular, non-symlinked `project.json` and the matching package derived from its Scene entry (`scene.json` → `scene.pkg`, `gifscene.json` → `gifscene.pkg`), then launches the provider with the assets path and FPS, quality, scaling, mute, interaction, SceneScript, audio-response, and user-property settings.
3. Each launch receives a unique status-file path and token. Keira accepts readiness only when the response token, provider PID, and protocol version match and the provider reports ready after presenting its first frame.
4. `SIGUSR1` pauses and `SIGUSR2` resumes a ready provider. Stop/free-memory terminates the owned child; a later play may relaunch only a previously ready configuration.
5. The selected helper owns authored sound layers. The host suppresses extra
   copies on other displays and keeps previews and exports muted. The Swift
   helper receives a bounded 128-bin spectrum only with explicit audio opt-in
   and an active scene listener. Capture remains in the host.

[KeiraRenderer](../KeiraRenderer/) uses Swift, Core Image and Metal. It validates
host-issued destinations and native session tokens. A new project warms its
own graph off the presentation thread before replacing a live graph. The old
scene remains available when loading or drawing the first frame fails.
An opt-in [property interpreter](../KeiraRenderer/SCENESCRIPT.md) operates
on bounded expressions. There is no shell, unrestricted JavaScript or
system audio tap in the helper. See the [renderer guide](SCENE_RENDERER_COMPONENT.md)
for the current limits. Application wallpapers remain blocked.

## Playlist foundation

Playlist models, stable entry identifiers, versioned atomic JSON persistence,
editing UI, sequential rotation, seeded shuffled rotation, resumable rotation
cursors, precise intervals, and non-overlapping wall-clock schedule windows are
renderer-independent components. A schedule window may rotate the full playlist
or hold one entry, including windows that cross midnight. Persisted stable
display identities can independently assign wallpaper or playlist content to
each connected monitor, while named profiles restore a complete layout and may
also be selected by application rules. A one-time
persisted seed adds editable Aerials, category, Pictures, and Dynamic
Wallpaper playlists when those sources exist. Seed-version migrations can
rename recognizable starter playlists without recreating deleted playlists or
overwriting user-renamed ones.

## Performance policy

The desktop host combines system and display sleep, session activity, visible
and fullscreen windows, battery state, Low Power Mode, and manual pause.
WindowServer metadata describes visible app windows. Keira computes the union
of their rectangles on each display and compares the result with the user's
coverage threshold. Visibility and fullscreen actions apply to the affected
display. Global energy, audio, app-rule, sleep, and manual actions reach every
display. A spanned wallpaper uses the most restrictive display action. Keira
samples per-process Core Audio output only when an audio playback action is
configured.

Settings → **Playback** can apply a separate action at or below 10%, 20%, or
30% charge. Keira reads the internal battery's capacity from the existing
IOKit power snapshot when this rule is enabled and the Mac is drawing battery
power. This combines with the ordinary battery action and render limits. AC
power removes the low-charge condition immediately on the next power refresh.

System sleep and an inactive macOS user session release the desktop renderers.
A Lock Screen also releases ordinary desktop wallpaper windows and the
window-backed Scene providers. Native Lock Screen surfaces retain the separate
motion preference and ignore desktop occlusion while locked. Manual pause
remains latched through sleep, lock, and user switching.

Settings → **Performance** can cap Scene and Web frame rates and request lower
render resolution on battery. The caps are opt-in and never raise the normal
settings. Keira refreshes the affected Web renderers and gracefully restarts
owned Scene providers with the selected wallpaper when their budget changes.
Paused surfaces keep their frame until they are eligible to play, and AC power
removes the battery caps. Scene anti-aliasing, post-processing, texture mip
ceiling, shadows, volumetric lighting, reflections, render scale, and dynamic
resolution are explicit provider inputs. Requested MSAA is clamped to the
device's sample count. AVFoundation videos retain source timing and support a
preferred maximum resolution for HLS assets.

Thermal management in **Performance** is enabled by default. At serious
macOS thermal pressure, Scene and Web playback uses at most 30 FPS and
two-thirds render scale. At critical pressure the limits drop to 15 FPS and
half scale. The lower of the battery and thermal limits applies independently
to each setting. A stricter limit takes effect immediately. A less restrictive
limit waits for one minute below the current pressure level to avoid repeated
renderer restarts. These changes leave saved quality and pause choices intact.

**Live Scene Usage** samples dedicated, ready Scene helpers every two seconds
while the Performance page is active. The host reads `proc_pid_rusage` for
its own helpers, combining displays by wallpaper. CPU is the change in user
and system Mach ticks divided by elapsed Mach ticks, with 100% representing
one core. The page shows physical footprint, interrupt wakeups per second and,
when provided, the macOS process energy estimate in millijoules over the
displayed interval. The estimate excludes display power and other processes.
Shared video and Web processes cannot be attributed to a single wallpaper.
The page resets measurements after provider or project changes, missed reads
and long gaps. Samples stay in memory and are discarded when the page closes.

Scene pause and resume use `SIGUSR1` and `SIGUSR2`. Live mute uses the
`live-muted-v1` control capability, and a display-local stop releases the
provider for that display.

## Cache and network policy

Arbitrary wallpaper networking remains blocked. Desktop Web renderers can use
[per-project native services](WEB_WALLPAPER_NETWORK.md). A main-frame bridge
requests operations by name. Keira builds the requests using native media
state, user-entered coordinates or bounded asset identifiers from verified
project source. WebKit's direct network restrictions stay in force.

The [native media selector](WEB_WALLPAPER_NETWORK.md#system-now-playing)
prefers active Now Playing sessions. The signed, pinned MediaRemoteAdapter
framework and upstream script run out of process. Only read operations are
used. A shared stream is scoped to active Web media listeners and system
sharing. Per-player snapshots and scripting handle missing or paused
sessions. Core Audio can identify other active apps by name. External lyric
searches for additional players require a distinct per-wallpaper permission.

The user-facing Apple media network mode
controls only signed-catalog Apple media on Keira's exact HTTPS allowlist:
offline, desktop streaming only, or streaming plus validated on-demand downloads
for Lock Screen and Screen Saver integration. Keira reports its owned cache by
category, applies a configurable Aerial download budget during automatic prune,
and clears only regular files below its canonical cache root. Symbolic links are
never followed and files referenced by the active public screen-saver handoff
are preserved.

## Distribution

The SwiftPM packaging script uses an Apple Development identity when
available and falls back to ad-hoc signing for local development. For Release it enables hardened runtime, accepts an explicit
Developer ID Application identity through `KEIRA_SIGNING_IDENTITY`, signs the
nested Scene renderer, screen saver, and extension before sealing the app, and performs strict deep
verification. Release continuity requires every public build to use the same
Developer ID team and canonical Keira identifiers. The [distribution workflow](MAC_RELEASES.md) prepares a notarized ZIP and
optionally signs a Sparkle feed. A local development build skips notarization.
Direct Steamworks integration would also require publisher authorization and a
non-App-Store distribution path; the current acquisition paths intentionally
avoid linking Steamworks. See [Keira identity](IDENTITY.md).
