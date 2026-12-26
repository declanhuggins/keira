# Using Keira on Mac

[Installation](../README.md#get-keira) · [Compatibility](COMPATIBILITY.md) · [Get help](../README.md#support)

## Mac features

- **File → Open Wallpaper Editor** opens an independent [visual editor](WALLPAPER_EDITOR.md). Save editable drafts or export a local Web wallpaper. Right-click a downloaded 2D Scene and choose **Edit a Copy…** to preview changes live, add layers, edit effects and keyframes, and save a local version independent of Steam.
- **Wallpaper → Preview in New Window** and **Start Interactive Saver** play a selection without replacing the desktop. Control-click a Scene to export a Live Photo pair or Android MP4. See [Mac controls, automation and exports](MAC_WORKFLOWS.md).
- **Settings → Automation** lets you choose a wallpaper for light mode, dark mode, sunrise, sunset or the current Space. Choose a city or use your current location once for sunrise and sunset. Space assignments last until Keira quits. The Mac bundle includes Shortcuts and a Focus Filter.
- **Settings → Playback** sets default scaling and audio. Choose **Default** in a wallpaper’s inspector to follow these preferences, or set its scaling and audio independently.
- **Settings → Performance** lets you cap Scene and Web wallpapers at 15, 30 (default), 60, or 120 FPS. Actual playback depends on display refresh rate, rendering load, and power and thermal limits. This page also shows individual Scene process readings and thermal controls. See the [matched benchmark jobs](BENCHMARK_WEEKEND.md).
- [Steam downloads](STEAM_DOWNLOADS.md) covers one-click access to shared asset setup, supported single-base Workshop presets and optional update checks. [Importing local movies](LOCAL_VIDEO.md) explains the WebM and MKV fallback.
- [Release preparation](MAC_RELEASES.md) covers signing, notarization, draft releases and optional signed updates. See [licensing](../LICENSING.md) for the scope of the MIT distribution.

## Menu bar

Command-click individual wallpapers or Shift-click a range to manage them
together. The inspector and right-click menu offer group actions including
Hide, Favorites, Add to Collection, Show in Finder, and Copy. Select items
in Hidden to unhide them, or in a collection to remove them from it.

Drag any selected thumbnail onto a collection in the sidebar to add the
whole selection. The badge shows the selection size and the highlighted
row shows the destination. Keira skips wallpapers already in the collection.

Right-click a collection in the sidebar to play, edit, change its icon, or
delete it. Drag between rows to change the sidebar order. Your wallpapers
stay in the library when you delete a collection.

Click the Keira menu bar icon to see the current wallpaper and playback status.
Click a thumbnail to apply it, or choose Favorites or a collection and press
Play to rotate through it. Favorites rotate every five minutes in thumbnail
order for this session. Next and Stop control the running rotation even while
you browse another collection. Force Play temporarily overrides an automatic pause, suspension,
or mute. Use Playback Rules restores normal behavior immediately. The override also ends
when the interruption clears or changes, playback stops, or the Mac locks or
sleeps. Keep Paused holds a pause after the rule ends. Open the ••• menu for
playback overrides, Playback Settings, and Application Rules.
Stop Rotation keeps the current wallpaper. Stop Live
Wallpaper also cancels the active collection. Play restarts the stopped
wallpaper on its own during the current session. Quick Settings opens a specific
settings page or applies a saved display profile.

## Keyboard navigation

Press **⌘F** to search the Library, Discover or Settings. In Settings this also
reveals a hidden sidebar. Press Escape to clear the search. Use **⌃⌘S** to show
or hide the sidebar and **⌥⌘I** to show or hide the Library inspector.

Use the arrow keys while the grid has focus. **⌥⌘←** and **⌥⌘→** select the
previous and next wallpaper in the Library or Discover. In the Library,
**⌘Return** applies one selected wallpaper. **File → New Collection…** (⇧⌘N)
opens a collection editor with the current selection.

**⌘R** refreshes the active browser. In Discover, use **View → Back** and
**View → Forward** to revisit pages. Settings → Keyboard Shortcuts lists
more commands and lets you configure global shortcuts.

## Current compatibility

| Wallpaper type | Status |
| --- | --- |
| Image | Native AppKit rendering |
| Video (`mp4`, `mov`, `m4v`, `mkv`, `webm`) | AVFoundation playback with optional local FFmpeg conversion for unsupported Matroska files |
| Web (`html`) | Sandboxed local WKWebView host with a partial Wallpaper Engine property bridge; remote subresources and Web Workers are blocked |
| Scene (`*.pkg`) | Built-in first-party Metal renderer helper; experimental compatibility varies by project |
| Application | Intentionally blocked (Windows executables and untrusted code) |

## iOS companion

The iPhone and iPad companion supports iOS and iPadOS 26 or later. Pairing with the native host built into
Keira for macOS is required. Discover selects Wallpaper Engine projects, then
the desktop renders a phone-ready result in an isolated background session and
sends it through a bounded SHA-256-verified protocol. Keira
starts, advertises, and stops that service itself; pairing is a QR scan and does
not require Node.js or a separate command. The portable Node companion remains
a Windows bridge and protocol-development fixture.

The app provides full-screen foreground playback, Vision-powered subject
separation with touch/motion parallax and clock occlusion, still/depth-aware
HEIC candidates, original-video and paired Live Photo exports, Photos handoff,
and App Intents for Workshop acquisition and user-owned Shortcuts automation.
Application projects remain blocked. Catalog artwork is never promoted to the
wallpaper: Keira Desktop renders the original Image, Video, Web, or Scene on
a phone canvas only when requested. Keira’s Swift scene renderer stays
on the Mac and iOS receives ordinary encoded media.

iOS exposes no public wallpaper setter or third-party PosterBoard provider, so
Keira cannot silently replace or continuously render behind the system Lock or
Home Screen. It exports compatible assets and guides the user through Apple's
wallpaper editor. Debug/internal builds can include an isolated experimental
toggle for the undocumented Wallpaper Settings URL; Release builds compile it
out and never write system databases. See the
[iOS README](../iOS/README.md) and [mobile architecture](IOS_COMPANION.md).

## Discover and the library

Keira reads known PKGV0001–0024 containers and loads the package selected by `project.json` without extraction. Scene playback is experimental and off by default. The [renderer guide](SCENE_RENDERER_COMPONENT.md) lists features available in the Swift implementation and remaining compatibility gaps.

Search Settings by category or keyword, such as “battery”, “pairing” or “API key”.
Select a key combination in Keyboard Shortcuts to edit it. Steam Workshop
keeps the console commands under Set Up or Repair. In About, open Help to
contact support or show the renderer log in Finder.
Hide mature content is on by default in Settings → General. Existing
installations keep their previous content visibility preference. With this setting on,
Discover requires an explicit Everyone rating for each Workshop collection and
each wallpaper, including those inside collections and on creator profiles.

Enable **Show Discover in the sidebar** in Settings → Steam Workshop.
Discover and Sets appear below Hidden. Choose how to use Steam on this Mac.

- **Guest** searches and filters public Workshop results. Select a wallpaper and
  choose **Sign In to Steam** to manage subscriptions, or **Download** to set
  up a local copy. Guest pauses saved connections without deleting them.
- **Steam** shows Steam’s **Subscribe** or **Unsubscribe** button in the
  inspector. Sign in on Steam Community inside Keira. If the sheet stays open
  after signing in, choose **Check Sign-In**. For dependencies or extra
  confirmations, **Review on Steam** opens the full item inside Keira.
- **API Key** uses a personal Steam Web API key stored in Keychain for native
  subscription buttons, creator pages and additional featured content. Keira
  asks for confirmation before unsubscribing with the API key because Steam
  may remove downloaded files.

All three support search, filters, rankings, recommendations, infinite scrolling
and pasting a public Workshop link or item ID. Steam receives your search terms.
Without a key, Keira reads Steam's public listings. If those pages change,
Discover can fall back to a smaller featured catalog with local search.
The content rating and Approved filters still apply.

**Subscribe** from Discover uses the running Steam client if Wallpaper Engine
is set up there. Otherwise Keira uses [Local Downloads](#download-a-local-copy-without-the-steam-desktop-app)
and prompts for setup if necessary. **Download** saves an independent copy
without subscribing. It also works without Steam Community sign-in or a key.

Turn on **Apply wallpapers with one click** (the lightning bolt) to apply the
wallpaper when its files are ready. With it off, the download goes to Library.
Choosing a newer wallpaper or pressing Stop cancels pending automatic playback.
Steam downloads can take time. Keira checks for completion for up to three
minutes. For longer transfers, check Steam Downloads and refresh Library.

Discover starts with Approved selected under Features. Clear that filter to
include other wallpapers. Recommended shows recently approved wallpapers,
popular picks, a seasonal row, recommended creators and recommended collections.
Select Trending for a flat list with a time window. In Workshop Collections,
Featured First includes curated and yearly cards, while Top Rated uses
Steam’s ranking alone. Relevance is available for Workshop keyword searches.
The season follows the calendar month. More popular topics load in batches
as you scroll, with a different starting topic each day. Recently Approved
uses publication date because Steam does not supply an approval date.
A gold trophy marks approved wallpapers. Filters carry through Show All.
With recommendations enabled, Discover checks Wallpaper Engine’s public
[Explore feed](https://www.wallpaperengineapi.com/api/explore/v1) for new
creators, keyword searches and collections every six hours while browsing.
Personalize topics from my library is available with Steam sign-in or a key
and defaults to on. Keira matches installed Workshop titles, repeated phrases and genres
on your Mac, giving favorites extra weight. Hidden items, local files and
age-filtered projects are excluded. Steam receives the resulting keyword
queries as you scroll. The Explore service never receives your library.
If the service is unavailable, Keira keeps the last usable list for this
session or uses the built-in topics and Steam results. Seasonal collections
include Halloween. Steam availability and your age settings determine which
cards appear. Additional wallpaper filters hide the collections row.
With an API key, Best of 2016 through Best of 2026 use Wallpaper Engine’s yearly cover IDs
and Top Rated searches by publication year. They appear in Recommended
Collections and the default Workshop Collections listing. Each starts
with Anime, MMD and Unspecified excluded. Clear Filters keeps the year.
Later years appear automatically once a qualifying top-rated, approved
Everyone wallpaper is available as cover art.
First pages can be reused for two minutes. Discover grids load the next page
automatically as you approach the bottom. If Steam returns an error, use
Try Again to continue from the current position.

Workshop Collections opens public Steam collections separately from your local
collections. Single-click a collection to preview it in the inspector, then
double-click its tile or choose Open Collection to browse its contents.
Use the toolbar’s Back and Forward buttons (⌘[ and ⌘]) to revisit Discover
pages. With a key, click a creator name in either inspector
to see their public wallpapers in Keira. Otherwise use the Steam creator link.

In API Key mode, Keira looks up creator names in batches for visible Discover
tiles. In the Library, it can send Steam the selected Workshop ID and up to
four nearby IDs in each direction. Keira reuses names and resolutions for
up to ten minutes. Pausing on a wallpaper or hovering over a recommended
creator can preload their first page and up to two small previews.

Inside a collection or creator profile, use
the sidebar filters, title search, and toolbar sort menu to refine the whole
list. The default order is the curator’s sequence or the creator’s most recently
updated uploads. Refinements can fetch up to 10,000 entries, reusing the last
list for two minutes. If a profile cannot be resolved, the inspector
shows the source instead. Installed results use the Library inspector, including
wallpaper properties. Unsubscribe keeps the current item available for
re-subscription until you change selection. To unsubscribe in bulk, select
multiple Library tiles and right-click **Unsubscribe from Workshop…**.
Confirm the number of subscriptions to remove from the account linked to
your API key. Local wallpapers and unsubscribed items are skipped.
Steam handles file removal and
downloads. Grid tiles request smaller Steam images and show the first frame
of animated previews. The inspector shows a matching thumbnail while the
original preview loads. Discover reuses recently viewed images in memory and
can preload up to two resized thumbnails ahead on each visible shelf.

The menu bar lets you browse Favorites or any collection without starting
rotation. Thumbnails follow the library’s sort field and direction without
changing the collection’s playback sequence. Click a square thumbnail to apply it or secondary-click for favorite,
collection, and Finder actions. Applying a wallpaper manually stops rotation.

Collections (formerly Playlists) keep the existing `playlists.json` file.
Collections include versioned JSON persistence, stable entries, editing UI,
deterministic sequential/shuffled rotation, resumable cursors, and live
scheduling. Set the default rotation in hours, minutes, and seconds, with a
one-second minimum. Each non-overlapping daily window starts and ends at a
chosen minute and can use its own rotation interval or hold one wallpaper. Per-display collection assignments rotate
independently. Keira seeds editable Aerials, category, Pictures, and Dynamic
starter collections once. Users can delete them permanently.

Choose a collection in the sidebar to browse it, or use the collection name at
the bottom of the library to change the destination for Add Selection without
changing the grid. Play starts rotation. Expand the tray to browse all entries
by scrolling or using the page arrows. Click a preview to select it and
double-click to apply it. Instant apply also applies a single click.

In the expanded tray or the collapsed tray’s ellipsis menu, choose Edit to search for wallpapers, drag entries into order,
or set the interval and schedule under Playback & Schedule. Save commits the
edits. The ellipsis menu includes New Collection and Manage Collections, plus
actions that don't fit in narrower windows.

Right-click a collection preview to apply it, add it to another collection, or
remove the entry. Removing an entry also clears its schedule references and
leaves the wallpaper files in place. A schedule with equal start and end times
covers the entire day. Overlapping windows must be adjusted before saving.

Built-in macOS wallpapers keep their Apple names in every translation language.
Select a dynamic macOS picture and open **Wallpaper Properties → Appearance**.
Light and dark pairs follow macOS by default. You can also choose a fixed
Light or Dark frame. Scheduled pictures default to **Dynamic (Local Time)**,
with **Follow macOS**, **Day**, and **Night** available as overrides. Solar
pictures use an approximate local clock cycle without requesting your location.
Keira saves this choice separately for each picture.

On macOS 26 or later, Settings → Translation enables optional on-device
translation of wallpaper titles, descriptions, and property labels. Choose a
target language and use Language Downloads to prepare missing pairs. English
is the default target. Automatic translation is off by default. Keira keeps
the original metadata. With title translation enabled, the library and collection
picker match both original and translated names, even for wallpapers you have
not scrolled to. Keira caches translated library titles on this Mac across
launches. Turning off title translation clears that cache. Title sorting
uses the displayed names once indexing finishes. The inspector shows both
names, and the Copy menu lets you choose either. Use Refresh Translations after
installing languages outside Keira. Discover searches Steam with the exact
query you enter and supplements its results with matching translated titles
from up to 120 recent Workshop items under the same filters and sort order.
Those matches stay in memory and are counted separately from Steam results.
Translated descriptions keep formatting, links, and images. Show Original
switches back to the source text. Keira prioritizes visible text and batches
background title translations by language. Code, URLs, and text beyond the
description translation limits stay in the original language.

Playback policy measures overlap-safe WindowServer coverage independently for
each display and can apply the visible-application action at a configurable
1–100% threshold. Playback shows live coverage while you drag the slider
when the selected action is Mute, Pause, or Stop and free memory. It also supports a
separate action at 10%, 20%, or 30% internal battery charge while unplugged.
Configurable system-wide
hotkeys provide pause/resume and previous/next controls; compact Library mode
uses unmodified Left/Right arrows. Cache & Network settings expose allowlisted
Apple-media streaming/download policy, an Aerial disk budget, automatic pruning,
per-category disk use, Finder access, and safe cache clearing that preserves the
active screen-saver handoff.

Use the Library toolbar to change the sort field and direction. In narrow
windows, look in the toolbar overflow menu for additional actions. The slider in the lower
right of the grid remembers your preferred thumbnail size. Hover over a card
or select it to reveal the heart. Favorites keep the heart visible. The accent
outline marks selection, while the status badge indicates playback.
The inspector uses the same square, edge-to-edge preview as the grid. Expand
Features to see all feature filters. Click the magnifying glass or press
Command-F to search. Tiles resize continuously and reflow into new columns
as you drag the window or a divider. Preview upgrades resume after the drag.

The native library now includes persistent local favorites, metadata-aware
sorting, and filters for type, rating, source, aspect family, resolution, tags,
customization, audio response, and compatibility. Wallpaper cards and the
detail inspector expose Apply/Restart, Favorite, Finder, Workshop, unpack, and
copy actions without requiring a shortcut menu for the primary workflow.
Wallpaper properties persist per project; compatible Scene providers apply
them through a coalesced live channel without restarting or flashing the
wallpaper. Transient success/status feedback dismisses itself, while the active
state remains visible in the window status bar and menu-bar utility.

### Image filters

Open **Wallpaper Properties → Color Options → Image Filter** to compare
full-strength previews on a still from the selected project. **Classics**
includes 25 original color grades modeled on Wallpaper Engine's presets.
**Keira Effects** adds Hybrid Thermal, Night Vision, Neon Trace, Ink Print,
Glass Mosaic, Dream Bloom, Silver Screen, and Soft Focus.

Click a tile or use the arrow keys to try filters on the active wallpaper.
Press Return or click outside to keep your choice. Escape restores the filter
and strength you started with. Use **Filter Strength** to tune the effect from
0 to 100%. Double-click the slider to restore full strength. **None** clears
the filter and keeps your other color adjustments. Keira saves the selection
and strength with each wallpaper.

## Scene renderer

[KeiraRenderer](../KeiraRenderer/) is an independent MIT implementation in Swift,
Core Image and Metal. The app embeds a separate `KeiraSceneRenderer.app`
under `Keira.app/Contents/Helpers`. The host checks the token, process ID
and protocol version before accepting a first frame. Supported scenes can
respond to live property changes without restarting the helper.

The Swift renderer now supports selected animated materials, video and
sound layers, path following, scripts, 3D meshes, lighting and native surface
handoff. Compatibility varies by project. Binary model formats, Puppet rigs,
general shaders and full SceneScript behavior remain open. The separate
compatibility helper is still available for configured local builds.
The [renderer guide](SCENE_RENDERER_COMPONENT.md) explains how to
build and test each version and when it is safe to switch.

## Screen saver and Lock Screen

Keira builds and packages a public `Keira.saver` module. On macOS 14 and later,
it shows native pictures and muted/looping videos on the system-owned screen
saver surface; Scene projects use a validated GPU-completed first-frame
snapshot and Web projects use a bounded WebKit snapshot, with authored previews
as the last-resort static fallback.

On macOS 26 and later, developer builds can install a separate experimental wallpaper
extension that supplies picture, video, and compatible Scene content directly
to WallpaperAgent's desktop and Lock Screen surfaces. The built-in Scene
renderer includes Keira's live IOSurface bridge; if a validated live surface is
unavailable, its display-resolution rendered snapshot is used before the
authored preview. The public Mac ZIP excludes this extension. This route uses private Apple frameworks
and an undocumented wallpaper-store format, is not App Store compatible, can
break after an OS update, and has not yet proven simultaneous live Scene output
across multiple Spaces/displays. After the first publication, macOS requires the
user to select a Keira item once in Wallpaper Settings and enable Show as Screen
Saver. Choose the single **Keira** tile. It follows the current wallpaper as
you switch in the app. The same tile appears in Screen Saver settings.
The standalone saver is optional. Settings → Lock Screen & Saver shows one
status for the selected integration. Use the System Settings links to select Keira. Expand
Troubleshooting to repair the live wallpaper or install the optional saver.

Keira also synchronizes a physical-native-resolution representative image through
`NSWorkspace`, with the selected Fill/Fit/Stretch/Center composition baked for
each display, so the transparent menu bar and macOS transitions do not reveal a
low-resolution or differently cropped background. Once the native provider is
selected, Keira stops calling `NSWorkspace` because that API would replace and
evict the live provider. See
[Screen saver](../ScreenSaver/README.md) and
[Native Lock Screen bridge](SCENE_LOCKSCREEN_BRIDGE.md).

## Download a local copy without the Steam desktop app

Select **Download** on a wallpaper to set up and continue with that item. See [Steam downloads](STEAM_DOWNLOADS.md) for automatic shared asset setup, supported presets and optional update detection.
You can also choose **Settings → Steam Workshop → Local Downloads → Set Up…**.
Enter the Steam account name that owns Wallpaper Engine. **Install and Continue**
fetches the optional [DepotDownloader 3.4.0](https://github.com/SteamRE/DepotDownloader/releases/tag/DepotDownloader_3.4.0)
helper from SteamRE. Only approve a Steam Guard scan you initiated here for
DepotDownloader. Setup verifies the saved sign-in and switches Guest to Steam.

Choose **Download** on a Scene, Video or Web wallpaper in Discover.
The helper reuses its local session until Steam requires another sign-in.
No desktop Steam installation, Workshop subscription or Web API key is needed.
Steam checks access to Wallpaper Engine separately from Community sign-in
and API keys. Transfers go directly through Steam. Use **Disconnect** to
delete the helper's session on this Mac. **Sign Out** clears the separate
Community browser session. Guest pauses both.

The validated copy appears under Library. Update checks leave existing projects untouched. The experimental importer accepts projects up to
8 GiB and 20,000 entries. Some scenes require additional shared assets from
a Wallpaper Engine installation. If you prefer to use the desktop Steam client
and subscribe for automatic updates, use the steps below.

## Downloading your Steam subscriptions on this Mac

The simplest experimental path uses the normal Steam client you are already signed into. It downloads the Windows files but does not run them and does not require Wine or a virtual machine:

1. Open Keira Settings → Steam Workshop → **Open Steam Console**.
2. Enter these commands one at a time:

```text
@sSteamCmdForcePlatformType windows
app_install 431960
app_start_validation 431960
```

3. Let both the Wallpaper Engine app download and its Workshop download finish, then restore the normal platform with:

```text
@sSteamCmdForcePlatformType macos
```

This sequence was verified on macOS on July 14, 2026: Steam installed app 431960, created its app manifest, loaded the signed-in account's Workshop subscription ledger, and began downloading those items. The Steam console behavior is undocumented, so Keira continues to label it experimental. Wallpaper Engine itself remains unlaunchable on macOS; the purpose is only to let Steam populate `steamapps/workshop/content/431960`. Keira scans completed items in that folder automatically.

When Discover is enabled with a user-provided Steam Web API key, an item can also be subscribed or unsubscribed directly from its Keira inspector. These account actions use an undocumented Steam user endpoint and may stop working if Steam changes it; **Open Workshop Page** remains available as a fallback. Steam still performs and authorizes every download.

Keira for macOS also hosts its installed, validated library for iPhone and iPad
directly. Enable it under **Settings → iPhone & iPad** and scan the QR code; no
separate server is required. See the exact [pairing and Bonjour
contract](COMPANION_PAIRING.md). If content lives on a Windows Steam
installation, the dependency-free [Windows bridge](../Companion/README.md) can
mirror only Steam's completed downloads over a trusted private network without
handling Steam credentials.

## Finding already-downloaded wallpapers

Keira checks every Steam library declared by the macOS Steam client for:

```text
steamapps/workshop/content/431960/<workshop-item-id>/project.json
```

You can also add a copied Workshop content folder or import an individual project directory. A Windows Workshop folder can be copied without changing its contents.

## Web wallpaper services

For music wallpapers, enable **Settings → Wallpaper Access → Share media metadata**.
Under **Media players**, choose which players to include. Apple Music and
Spotify are selected initially. A playing app takes priority over paused apps.
Choose **Browsers and other Now Playing apps** for system media, including
browser sessions. Private windows can publish titles and covers. No browser
installation is needed. Use the switch beside each wallpaper under
**Synced Lyrics** and **Album Artwork** independently. Enable
**Include browsers and other players** to send music metadata from this
source to LRCLIB. In Kinetic Lyrics choose **Auto** or **LRCLIB**.
See [system playback and privacy](WEB_WALLPAPER_NETWORK.md#system-now-playing).

## Safety defaults

- Web projects receive a local read root that can include user-selected assets.
- Remote HTTP(S), WebSocket, and FTP subresources, top-level network navigation, and popup windows are blocked.
- Web Workers and Shared Workers are disabled in this MVP because worker-global WebTransport can bypass WebKit content-blocking rules; worker-dependent wallpapers are therefore not yet compatible.
- Experimental Scene playback runs in the bundled, separately executable renderer helper and must be enabled explicitly. SceneScript and audio response have independent opt-ins and default to off.
- The separate Scene helper remains unsandboxed. The Swift renderer has no JIT entitlement. See the [renderer guide](SCENE_RENDERER_COMPONENT.md) for its input and presentation boundaries.
- Application wallpapers are never executed.
- Keira never asks for or stores Steam credentials and does not spoof Wallpaper Engine's App ID.
- Playback pauses for fullscreen applications, display sleep, and system sleep according to the selected performance policy.
