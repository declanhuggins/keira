# Wallpaper compatibility on Mac

Keira runs on Apple silicon Macs with macOS 26 or later. Wallpaper Engine
projects marked **Scene** use Keira’s [native renderer](SCENE_RENDERER_COMPONENT.md).
Some effects may look different from the Windows version or be missing.
Some projects won’t play.

[Scene playback](MAC_GUIDE.md#your-first-workshop-wallpaper) is on by default. Self-contained projects work offline. Some projects need Wallpaper Engine’s [shared assets](STEAM_DOWNLOADS.md#shared-scene-assets).
New installs enable SceneScript and audio-responsive visuals. You can disable them independently in **Settings → Scene Wallpapers**.

See the [format table](MAC_GUIDE.md#current-compatibility) for other wallpaper
types. The Mac download includes [animated Lock Screen support and a standalone screen saver](MAC_GUIDE.md#screen-saver-and-lock-screen).

## Mac playback support

- Wallpaper Engine video projects use AVFoundation on macOS. Desktop and
  independent preview playback can also prepare local WebM, MKV and WMV projects through
  an optional copy of FFmpeg. [Loose video import](LOCAL_VIDEO.md) saves a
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
  execute, catalogue, or present the `.appex` screen saver bundles.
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

## Scene playback

Keira opens the package named by the Scene entry in `project.json`. This is usually `scene.pkg`. Keep the project folder intact and [install the shared assets](STEAM_DOWNLOADS.md#shared-scene-assets) if Keira asks for them.

The [feature map](SCENE_FEATURE_COVERAGE.md) covers motion, lighting, particles, models and scripts. Some custom shaders, effects and 3D models can look different or prevent playback. The [renderer guide](SCENE_RENDERER_COMPONENT.md) explains the supported formats and resource limits.

## iOS companion boundary

The iPhone and iPad companion is in development. This table describes the
source target for contributors. The Mac release omits the pairing service.

| Type | iOS development build |
| --- | --- |
| Image | Native full-screen image plus Vision subject layers, touch/motion parallax, interactive export cropping, still export, and experimental auxiliary-disparity HEIC export |
| Video | Native foreground loop, interactive Live Photo export cropping, original-video export, and paired Live Photo authoring |
| Web | Local WKWebView with off-root navigation and remote transports blocked |
| Scene | Mac-rendered still when available (authored preview fallback), plus depth/export treatment |

iOS 27 exposes no public wallpaper setter, third-party PosterBoard provider,
clock-layer API, or way to force Depth Effect/Spatial Scene eligibility. It
also suspends foreground renderers after backgrounding. Keira therefore saves
PhotoKit assets with the selected Keira export crop baked in, then leaves final
assignment, optional crop refinement, motion, clock, and depth choices in
Apple's wallpaper editor. Debug/internal builds may include an
undocumented Settings URL handoff, but Release builds compile it out; restricted
PosterKit APIs and entitlements are not part of the app.

The companion uses a still image for Scene projects. Live Scene playback requires the Mac renderer. See [iOS companion architecture](IOS_COMPANION.md).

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
key authorizes Local Downloads.

## Local Workshop downloads

On macOS, Discover offers **Download** for individual Scene, Video and Web
projects. Sign in through Steam Guard with an account that owns Wallpaper Engine.
Set it up from Discover or Settings. Reconnect if Steam expires the session.
This path does not require the
Steam desktop app, a Web API key or a subscription. For scenes, Keira can
also [install shared assets from Steam](STEAM_DOWNLOADS.md#shared-scene-assets).
[Update checks](STEAM_DOWNLOADS.md#checking-for-updates) leave local copies
unchanged. Changes to Steam’s client protocol can affect sign-in and transfers.

## Workshop subscription acquisition

Steam's public `ISteamUGC` subscription enumeration runs in the current application's App ID context, so Keira does not ship `steam_appid.txt` for app 431960 or impersonate Wallpaper Engine. Instead, it supports user-controlled paths that leave Steam authoritative:

- When the user has enabled Discover and supplied their own Steam Web API key, Keira can send one-item subscribe and unsubscribe requests to Steam's undocumented `IPublishedFileService` user endpoints. The key remains in Keychain and is sent only as an HTTPS request header to `api.steampowered.com`; Steam still validates account access and owns the download. Because Valve does not document these endpoints, Keira labels the action experimental and retains the normal Workshop page as a fallback.
- Steam’s macOS console can request the Windows app files. This option relies on undocumented client behavior and can stop working after a Steam update.
- Debug builds of Keira for macOS can share the validated library with paired
  iPhone and iPad devices. The Mac manages the listener, QR code and Bonjour
  advertisement without a separate Node service. A saved Mac Steam API key can trigger only
  a best-effort subscription request after public details confirm app `431960`;
  Steam remains authoritative for downloading.
- A Windows companion can mirror only the files that the official Steam client has already completed. It does not sign in, scrape a session, or request a Steam password.

Keira also safely scans existing or manually copied Workshop folders. None of these paths bypass ownership checks: the user's authenticated Steam client performs the downloads.
