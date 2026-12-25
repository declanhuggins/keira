# Web wallpaper services

Web wallpapers run locally. Supported desktop projects can use selected online
services through Keira. The wallpaper cannot open arbitrary network connections.
Library scans, previews, the editor and mobile renditions receive no service
permissions.

## Using Kinetic Lyrics

1. Enable **Settings → Wallpaper Access → Share media metadata**. Allow
   macOS Automation access to the player if prompted.
2. Under **Synced Lyrics**, switch on the wallpaper and confirm. Enable
   **Album Artwork** separately.
3. Leave the wallpaper’s provider at **Auto** or select **LRCLIB**. Keira
   reloads the active page on all its displays after permission changes.
   Choose **Keep Offline** to decline, or turn off either switch to revoke.

The lyrics status in Settings distinguishes an offline wallpaper, a service error, an
unsupported provider, and a response without timed lyrics. A match can still
be rejected by a wallpaper’s own scoring rules. A track may have only line
timing, only plain text, or no matching recording. Audio response is separate.

## Which player supplies the track?

[Wallpaper Engine](https://docs.wallpaperengine.io/en/web/audio/media.html)
supports players that publish to the Windows media overlay and provides a player
blocklist. Its documentation does not specify the tie-breaker. Windows exposes
a [current session](https://learn.microsoft.com/en-us/uwp/api/windows.media.control.globalsystemmediatransportcontrolssessionmanager.getcurrentsession)
selected by the OS. Apple’s [Now Playing framework](https://developer.apple.com/documentation/nowplaying)
lets apps publish their own sessions. Keira reads published sessions through
[MediaRemoteAdapter](https://github.com/ungive/mediaremote-adapter/tree/v0.9.1).
The adapter uses Apple’s private MediaRemote interface and may stop working
on a future macOS release. It runs locally. No browser software, Developer
mode, screen recording, Accessibility access or audio capture is required.

## System Now Playing

1. Turn on **Settings → Wallpaper Access → Share media metadata**.
   In **Media players**, include **Browsers and other Now Playing apps** for
   system-wide playback. Music and Spotify are selected initially. Saved
   player exclusions remain in effect. Previous site-specific permissions
   do not turn on system-wide sharing.
2. Play media in any app that publishes to Control Center. The reported title,
   artist, album, playback state, timing and cover depend on the provider.
   Some sites supply only a title. Keira cannot see which website or tab the
   browser is using. **Private windows can publish metadata too.** Turn off
   this source to exclude it.
3. To enable artwork on a compatible wallpaper, turn on **Album artwork**
   under **Wallpaper Access**. To enable lyrics from this source, turn on
   **Synced lyrics** and **Include browsers and other players**. Eligible
   titles and artists go to LRCLIB, including music reported by private
   windows. Explicit video, advertisements and titles without artists are
   excluded. For sessions without a media type Keira requires both an artist
   and an album before treating the item as music. Sites supply these fields,
   so classification is approximate. Disabling lyrics resets this extra grant.

The [reader](../Sources/Keira/Services/WebMediaIntegrationProvider.swift)
follows the playing system session. With synced lyrics enabled, an active
music player can supply a song while a video or unclassified browser session
owns the system controls. If the system session is unavailable, excluded or
paused, Keira checks enabled players individually. A playing source takes
priority over a paused one. With several fallback players it prefers a new
start or resume, then the existing selection. A unique Core Audio output
match, the frontmost app and stable order break ties.

| Player | Fallback when the system provides too little data |
| --- | --- |
| Apple Music and Spotify | Running player metadata, timing, Music artwork or the current Spotify cover. |
| Swinsian | Music metadata, timing and optional lyrics. |
| Apple TV | Video metadata, state and timing. |
| QuickTime Player and VLC | Display title, which can be a filename, state and timing. Idle documents count as paused only after observed playback. |
| Other audio apps | Optional display name and playing state when Core Audio can identify a regular app directly. No capture or lyrics. |

Native scripting fallbacks can request macOS Automation access for the player.
No wallpaper can send a playback command or specify an application to query.
The [monitor](../Sources/Keira/Services/SystemNowPlaying.swift) shares one
event stream across active Web displays with system-wide sharing enabled.
It uses full JSON snapshots, estimates playback position from the media clock
and rate, and bounds each message to 6 MiB and artwork to 4 MiB. Only the
latest event waits for delivery. The monitor stops when no active wallpaper
requests media updates. Player identifiers, original artwork bytes and
native service commands are never sent to the page.

## Supported operations

| Permission | Data and behavior |
| --- | --- |
| Synced lyrics | The current title and artist from an enabled music player go to [LRCLIB](https://lrclib.net/privacy). Keira answers supported `fetch` GET requests to `/api/search` and `/api/get` from that single search. It sorts timed results using duration locally. NetEase, KuGou, mood services and arbitrary searches stay offline. |
| Album artwork | Keira accepts Now Playing artwork, reads Music’s embedded artwork or retrieves the current Spotify image ID from `i.scdn.co`. It provides a PNG up to 512 pixels on its longest side, sampled colors and contrasting text colors. |
| Current weather | The coordinates entered in Keira are shared with [Open-Meteo](https://open-meteo.com/) and the wallpaper. Its [free service](https://open-meteo.com/en/terms) is for noncommercial use. Only the current conditions response for `/v1/forecast` is supported. Keira uses metric units and ignores page query parameters. |
| Download fonts | Up to six detected Google Fonts family names are requested from Fontsource through jsDelivr. Only Latin, regular weight WOFF2 is supported. No remote CSS is executed. |
| Download Unsplash images | Up to four static photo IDs from `images.unsplash.com` can populate HTML image elements present at load. Keira requests JPEGs, ignores the page’s query string and re-encodes validated images. |

Each contacted service can see the connection’s IP address. Nothing is enabled
by default. Keira recognizes literal references in HTML, JavaScript
and CSS. Dynamically constructed names, arbitrary remote scripts, XHR, other
providers and general Internet access are outside this compatibility layer.

## Boundaries

- The [desktop renderer](../Sources/Keira/Services/WebWallpaperRenderer.swift)
  blocks direct requests even with permissions enabled. Navigation is limited
  to host loads of the local entry document. Subframe navigation, popup
  windows, media capture requests and file panels are denied.
- The [permission store](../Sources/Keira/Services/WebWallpaperAccess.swift)
  uses a local fingerprint of the installation path, entry point and selected
  source files. HTML, JS, MJS, CSS, JSON, SVG and WASM are included. Scanning
  stops at 8,192 entries, 512 source files or 16 MiB of source. A failed scan
  or symbolic link disables services. A changed fingerprint requires approval
  for that version. Permissions are kept outside presets and page storage.
- The [session](../Sources/Keira/Services/WebWallpaperSession.swift) checks
  the web view, main frame, document, operation and active permission. It
  accepts no URL or request parameters from the page. Playback changes,
  pause and teardown cancel obsolete requests. The [client](../Sources/Keira/Services/WebServiceClient.swift)
  coalesces matching lookups across displays and caches responses in memory
  for up to 30 minutes, with 24 entries and 16 MiB total. It honors provider
  retry delays.
- The [transport](../Sources/KeiraWebTransport/KeiraWebTransport.c) uses
  macOS libcurl with normal TLS validation. It checks resolved socket addresses
  before connecting, rejects nonpublic address ranges, and uses only HTTPS
  on port 443. Redirects, proxies, cookies and shared credentials are disabled.
  Requests time out after ten seconds. A response must pass size, media type
  and operation-specific checks.
