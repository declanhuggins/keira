# Wallpaper compatibility on Mac

Keira plays supported Wallpaper Engine scenes on Apple silicon Macs running
macOS 26 or later. Its [native renderer](SCENE_RENDERER_COMPONENT.md) reads
the scene’s layers and animates them on your Mac. A scene can load with
missing effects, look different from the Windows version or fail to play.

[Scene playback](MAC_GUIDE.md#your-first-workshop-scene) is experimental and
off by default. It requires Wallpaper Engine’s [shared assets](STEAM_DOWNLOADS.md#shared-scene-assets).
SceneScript and system audio response are separate opt-ins. Keira blocks
executable Application wallpapers.

See the [format table](MAC_GUIDE.md#current-compatibility) for other wallpaper
types. The Mac download includes the standalone screen saver. The experimental
Lock Screen extension requires a separate build.

## Mac playback support

- Wallpaper Engine video projects use AVFoundation on macOS. Desktop and
  independent preview playback can also prepare local WebM, MKV and WMV projects through
  an installed Homebrew FFmpeg. [Loose video import](LOCAL_VIDEO.md) saves a
  playable project copy. For existing projects, the public screen saver,
  system image and native Lock Screen still use the original media or a
  validated preview when macOS lacks the codec. Desktop playback also falls
  back to that preview if conversion is unavailable.
- Apple wallpapers use the same Image and Video renderers. Keira reads local
  labels, previews, category/subcategory tags, and installed media while
  ignoring portrait Aerial variants. macOS Picture `.madesktop` descriptors
  stay searchable before their full media is installed; selecting one acquires
  and validates its exact allowlisted DesktopPicture MobileAsset package before
  the Image renderer sees it. The
  system Aerial catalog streams its full 4K video URLs from Apple's exact
  allowlisted HTTPS media host for desktop playback; catalog scans stay offline
  and arbitrary remote videos remain blocked. Animated Lock Screen and screen-
  saver integration reuses an Apple-installed movie or downloads a bounded
  local copy on demand, then publishes the complete video. The validated local
  preview remains only the failure fallback.
- Desktop video startup prepares a source-resolution still independently of
  motion, including paused startup after sign-in. Desktop playback and its
  startup poster use an in-memory sRGB description for local H.264 video
  with no color tags or a recognized SDR BT.601 or BT.709 matrix. Untagged
  movies use BT.601 through 576 coded rows and BT.709 above that. Coded
  matrices and video range are preserved. HDR, wide-gamut, custom gamma
  and ICC-tagged sources retain their native descriptions. Source files
  are unchanged. Default Apple Aerial selection
  and restoration reuse already-cached full-quality movies before trying the
  catalog's streaming URL;
  the cache-only lookup works when streaming is disabled and performs no download.
- Built-in entries in macOS's Other screen-saver category are not ingested into
  Keira's wallpaper library. Apple does not expose a public API for hosting
  those ExtensionKit processes as desktop wallpaper, so Keira does not load,
  execute, catalogue, or present the `.appex` screen saver bundles. Generic
  executable Application wallpapers remain blocked.
- Web projects run as local HTML, CSS, and JavaScript. Default preformatted code uses Windows console cell widths when possible. For missing Bahnschrift, the host uses local substitutes including Helvetica Neue Condensed Bold for bold condensed text and DIN Alternate for bold normal-width text. Missing Consolas falls back to Menlo. Glyph shapes and wrapping can differ. Author font declarations take priority. The bridge delivers authored property metadata and defaults on load, then sends changed values, including the author's slider bounds and combo options for changed controls.
- `project.json`, preview media, user-property definitions, the local Workshop directory structure, and known PKGV0001–PKGV0025 container tables can be read without launching Wallpaper Engine.
- macOS desktop windows, a shared or independently assigned Image/Video/Web wallpaper across connected displays, display-local pause/stop policies, and hardware-aware video playback are implemented independently of the Scene renderer. Scene playback uses one first-party helper per assigned display.
- macOS 26+ can host Keira media through the private wallpaper extension after
  the user selects a Keira item once in Wallpaper Settings and enables Show as
  Screen Saver. macOS does not expose supported third-party provider selection;
  Keira can automatically republish the catalog, repair provider registration,
  and refresh Settings, but verifies a current non-preview host instead of
  treating registration or wallpaper-store writes as selection success.
- The bundled Scene renderer exports one bounded, GPU-completed,
  display-resolution PNG per successful apply. Keira validates and atomically
  promotes it to the static desktop, public saver, catalog thumbnail, and
  native still fallback; authored previews remain the fallback for external
  protocol-v1 providers that do not implement this optional export.
- Playlists include versioned persistence, editing UI, deterministic
  sequential/shuffled selection, resumable rotation cursors, and live
  scheduling. New libraries receive a one-time set of editable Aerials,
  category, Pictures, and Dynamic starter playlists; upgrades rename only
  recognizable legacy starter names, and deletion remains permanent.
  Each display can follow a different [collection schedule](MAC_GUIDE.md#selecting-wallpapers-and-organizing-collections).
  Named display profiles save the layout and assignments.

## Why Scene is different

Published Scene projects normally contain a packed `scene.pkg`; some exporters select another matching package name in `project.json`, such as `gifscene.pkg`. The official documentation describes the authoring APIs but does not publish a complete binary package specification or a redistributable macOS runtime. A compatible implementation must reproduce a custom scene graph, assets, particles, models, puppet deformation, audio analysis, SceneScript, and shader translation. This is a rendering-engine project, not a file-extension handler.

Keira builds the [Swift scene renderer](SCENE_RENDERER_COMPONENT.md) as a separate helper. Scene playback is opt-in. The provider loads the package selected by `project.json` directly. Unpacking is available for inspection.

## Scene renderer boundary

Fresh builds use the in-tree MIT implementation. Its [tested subset](SCENE_RENDERER_COMPONENT.md)
includes selected 3D, material, media, audio and animation features. See
[stock materials and cameras](SCENE_RENDERER_COMPONENT.md#stock-materials-and-cameras)
for the supported shader pairs, world-space particles and limitations. The
following advanced playback notes describe the separate compatibility
build. Shared assets and Workshop content remain user-owned inputs.

### Wallpaper Engine 2.9 playback

| Authored feature | Keira coverage |
| --- | --- |
| Depth Shimmer and Water Overlay | Use the packaged effect passes, parameter defaults, masks and textures through the shared shader pipeline. If the project relies on shared effect files, point Keira at the Steam-installed 2.9 `assets` directory. |
| Paths | Reads open and closed cubic curves with authored handles. A child of a path layer can follow it by distance, animate progress with a local timeline and align to the tangent. With SceneScript enabled, a bound script or layer assignment can set `pathfollow`, `pathprogress`, and `pathalign`. |
| Path deformation | 2D strips support stretch, fixed length and reveal for flat image layers and rasterized text. This is limited to layers outside perspective, puppet and composition passes. Reveal feathering, per-character and per-word layout, non-parent path following and animated curve points are pending. |
| Particle paths | Reads typed path connections, emits along the linked curve and supports exact or additive path motion and path force on primary particle systems. Stationary curves reuse their transformed samples, and force queries skip distant blocks of segments. Nested per-particle child systems and full operator parity still need verification. |
| Animation | **Time of day** samples supported property timelines using the local clock. Opt-in SceneScript supports `engine.animate` with numeric and vector values. Global timelines, model animation state machines and their new SceneScript APIs are pending. |
| Wallpaper settings | The inspector displays authored titles, descriptions, dividers, local layout images and explicit group ends. Author-supplied translations use the macOS preferred language and fall back to English. Optional property translation includes menu choices. English translation can reuse the English half of a bilingual heading. Web wallpapers also receive the language code in `applyGeneralProperties`. |
| Other 3D and puppet features | 2.9 sprite layers, additional model blending, SSAO, PCSS, directional volumetrics, soft particles, blend trees and puppet appearances still need playback support. |

Keira's loader was checked against the two stock effect previews and all three stock particle path previews from Steam build 27291223. The effect shaders translated from GLSL to MSL with masks enabled and disabled. Final Metal playback and visual parity still need a WindowServer and Metal-enabled session. See [Wallpaper Engine's 2.9 changelog](https://steamdb.info/patchnotes/27291223/).

The integration currently has these limits and controls:

- playback is opt-in and uses one isolated helper per assigned display;
- SceneScript and system-audio response are separate opt-ins and both default to off;
- Keira supplies the Steam-installed shared assets plus FPS, quality, scaling, mute, interaction, and user-property settings;
- a Scene is not marked active until a local status response matches a per-launch token, child PID, and protocol version and reports readiness after the first rendered frame;
- `SIGUSR1` pauses and `SIGUSR2` resumes the provider. The helper stops its display-refresh callback when every Scene surface is suspended. Stop/free-memory terminates the owned provider process;
- material videos stay silent. Authored loop and single sound layers play their first local clip if decodable with live volume and mute. Random playlists and script-triggered playback are unsupported;
- the external helper remains unsandboxed and has not passed the broad compatibility acceptance gate.

Application wallpapers remain blocked regardless of the Scene-provider setting. The provider accepts Scene projects only and is not a general route for executing Workshop applications.

## iOS companion boundary

The iPhone and iPad companion is in development. This table describes the
source target for contributors. The Mac release omits the pairing service.

| Type | iOS development build |
| --- | --- |
| Image | Native full-screen image plus Vision subject layers, touch/motion parallax, interactive export cropping, still export, and experimental auxiliary-disparity HEIC export |
| Video | Native foreground loop, interactive Live Photo export cropping, original-video export, and paired Live Photo authoring |
| Web | Local WKWebView with off-root navigation and remote transports blocked |
| Scene | Mac-rendered still when available (authored preview fallback), plus depth/export treatment |
| Application | Rejected and never executed |

iOS 27 exposes no public wallpaper setter, third-party PosterBoard provider,
clock-layer API, or way to force Depth Effect/Spatial Scene eligibility. It
also suspends foreground renderers after backgrounding. Keira therefore saves
PhotoKit assets with the selected Keira export crop baked in, then leaves final
assignment, optional crop refinement, motion, clock, and depth choices in
Apple's wallpaper editor. Debug/internal builds may include an
undocumented Settings URL handoff, but Release builds compile it out; restricted
PosterKit APIs and entitlements are not part of the app.

The macOS scene renderer cannot run as a separate helper process on
iOS and cannot be linked into the MIT mobile process without changing the
licensing boundary. Scene artwork remains useful, but full Scene playback is a
desktop capability. See [iOS companion architecture](IOS_COMPANION.md).

## Web runtime boundary

Keira blocks remote HTTP(S), WebSocket, FTP, WebRTC, and WebTransport access for untrusted Web projects. Web Workers and Shared Workers are disabled in the current MVP because WebKit content rules do not govern every worker-global transport. As a result, local Web wallpapers that depend on workers are visible but may not function until the renderer moves to a stronger helper-process network sandbox.

With metadata enabled, the Web host uses [Now Playing](WEB_WALLPAPER_NETWORK.md#system-now-playing) for supported sessions. Browsers and other system players are optional and can include private windows. Keira checks individual players when the selected session is paused. Native readers cover Apple Music, Spotify, Swinsian, Apple TV, QuickTime Player and VLC. Core Audio can provide an optional app-name fallback. Metadata availability depends on the publisher and macOS version.

Optional [Web wallpaper services](WEB_WALLPAPER_NETWORK.md) mediate LRCLIB lyrics, Now Playing, Music and Spotify artwork, Open-Meteo current conditions and selected static fonts and images. These per-project options apply to desktop playback only. Other providers and direct network requests remain blocked.

The `audioprocessing` property reflects Keira's Web audio-response setting. Paused Web renderers stop audio capture and media polling. The optional battery cap limits animation callbacks and exposes a lower device pixel ratio to canvases that size their backing buffers from that API. CSS layout retains its full viewport.

When a page installs `wallpaperPropertyListener` after loading, Keira delivers
pending general settings, the most recent property values, and playback state.
Properties already handled stay handled if the page reassigns its listener.

## Wallpaper settings

The Inspector evaluates a bounded subset of display conditions including
boolean logic, parentheses, comparisons and typed property values. A hidden
group hides its controls. Groups start closed unless the author specifies
`open: true`. Scene option bindings compare the literal selected value.

Keira merges the current manifest with saved per-wallpaper differences.
On upgrade, values that match the current defaults can follow future author
changes. Different saved values are retained because older snapshots did
not record which settings the user chose. Reset removes the saved choice.
Normal app termination flushes pending edits.

Web file, texture and folder selections start empty. Selecting or clearing
one rebuilds the local WebKit read root, including when using Reset All.
A manifest path alone never grants access to a local file or folder.

## Wallpaper presets

The Inspector's **Wallpaper Properties → Presets** menu imports and exports
individual presets as Keira JSON. Open the receiving wallpaper before
importing. Workshop presets match by item ID, including copies in different
Steam libraries. Local presets can be imported into a local wallpaper of the
same format. Import saves a new named preset, and applying it separately
checks the target's current property types, ranges, and choices. The files
carry presentation and scalar settings. Local file, folder, and texture
selections remain with the wallpaper.

## Workshop access on macOS

Guest and Steam modes use Steam Community's public listing format. Changes
to that format may temporarily limit Discover to featured items and direct
links. Steam mode displays Steam's subscription control in the inspector.
When the page requires extra confirmation or its layout is unrecognized,
Keira offers the full Steam page inside the app. The API Key option adds
native subscription controls, creator profiles and curated rankings. Browsing and previews
require no Wallpaper Engine license. Neither a browser login nor a Web API
key authorizes the separate download helper.

## Local Workshop downloads

On macOS, Discover offers **Download** for individual Scene, Video and Web
projects. Steam Guard sign-in through the optional DepotDownloader helper
requires an account with Wallpaper Engine. Set it up from Discover or Settings and
reconnect if Steam expires the session. This path does not require the
Steam desktop app, a Web API key or a subscription. For scenes, Keira can
also [install shared assets from Steam](STEAM_DOWNLOADS.md#shared-scene-assets).
[Update checks](STEAM_DOWNLOADS.md#checking-for-updates) leave local copies
unchanged. Access, sign-in and downloading depend on Steam and the third-party helper.

## Workshop subscription acquisition

Steam's public `ISteamUGC` subscription enumeration runs in the current application's App ID context, so Keira does not ship `steam_appid.txt` for app 431960 or impersonate Wallpaper Engine. Instead, it supports user-controlled paths that leave Steam authoritative:

- When the user has enabled Discover and supplied their own Steam Web API key, Keira can send one-item subscribe and unsubscribe requests to Steam's undocumented `IPublishedFileService` user endpoints. The key remains in Keychain and is sent only as an HTTPS request header to `api.steampowered.com`; Steam still validates account access and owns the download. Because Valve does not document these endpoints, Keira labels the action experimental and retains the normal Workshop page as a fallback.
- The normal macOS Steam client can be asked through its built-in console to download the Windows app files. On July 14, 2026, installing and validating app 431960 was verified locally to create its app manifest, load the signed-in account's Workshop subscription ledger, and begin the Workshop download. This remains an undocumented client-console workaround and is presented as experimental.
- Debug builds of Keira for macOS can share the validated library with paired
  iPhone and iPad devices. The Mac manages the listener, QR code and Bonjour
  advertisement without a separate Node service. A saved Mac Steam API key can trigger only
  a best-effort subscription request after public details confirm app `431960`;
  Steam remains authoritative for downloading.
- A Windows companion can mirror only the files that the official Steam client has already completed. It does not sign in, scrape a session, or request a Steam password.

Keira also safely scans existing or manually copied Workshop folders. None of these paths bypass ownership checks: the user's authenticated Steam client performs the downloads.

## Unsupported application wallpapers

Application wallpapers are typically Windows executables. Running arbitrary Workshop executables would be both incompatible with native macOS and an unacceptable code-execution boundary. They remain visible in the library with a clear explanation but cannot be applied.
