# Web wallpaper services

Web wallpapers run locally. Supported desktop projects can use selected online
services through Keira. The wallpaper cannot open arbitrary network connections.
Library scans, previews, the editor and mobile renditions receive no service
permissions.

## Using Kinetic Lyrics

1. Enable **Settings → Wallpaper Access → Share media metadata**. Allow
   macOS Automation access to the player if prompted.
2. Under **Online Services**, choose the wallpaper, then turn on
   **Synced lyrics** and confirm. Enable **Album artwork** separately.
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
   under **Wallpaper Access → Online Services**. To enable lyrics from this source, turn on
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

Run `swift test --filter 'WebWallpaper|WebMediaIntegration|SystemNowPlaying'` with synthetic fixtures. The manual
experiment below records the original compatibility investigation.

## Windows baseline

The comparison covers Workshop Web projects. The installed Windows distribution
reports 2.9.50. The evidence below comes from published documentation and
release notes. No Windows runtime traffic was measured.

| Area | Wallpaper Engine | Keira today |
| --- | --- | --- |
| Network | Chromium can request web resources. Creators are encouraged to bundle essential assets. [Environment](https://docs.wallpaperengine.io/en/web/first/environment.html) and [author guidance](https://docs.wallpaperengine.io/en/web/first/gettingstarted.html) | Each wallpaper uses a nonpersistent WKWebView. Rules block HTTP(S), WS(S) and FTP before the page loads. Script-visible worker and real-time transports are restricted. |
| Files | Project files and explicitly selected files or permitted directory contents are readable. Symbolic links are rejected. [File rules](https://docs.wallpaperengine.io/en/web/first/environment.html#loading-local-files) | Keira grants a local read root, staging external selections in a temporary tree. Preserve containment and link checks independently of network policy. |
| Navigation and input | Workshop pages cannot redirect, load frames, open windows, use camera or microphone, or receive keyboard input. Manually opened URLs have different rules. [Environment](https://docs.wallpaperengine.io/en/web/first/environment.html) and [2.9 release notes](https://store.steampowered.com/news/app/431960/view/686398872497422522) | Only the initial host-authorized main document loads. Popup, remote and subframe navigations are blocked. |
| Storage | Local storage persists per display and is shared between wallpapers on that display. [Storage model](https://docs.wallpaperengine.io/en/web/first/environment.html#saving-data) | A fresh [nonpersistent store](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent%28%29) per renderer avoids sharing website data. Keep permission decisions outside JavaScript storage. |
| Music | Media integration is on by default and offers a player blocklist. The documented callbacks supply metadata, art and timing. [Media API](https://docs.wallpaperengine.io/en/web/audio/media.html) | [Wallpaper Access settings](../Sources/Keira/Views/WebWallpaperAccessView.swift) enable specific media players independently of audio response. [Media integration](../Sources/Keira/Services/WebMediaIntegrationProvider.swift) supports artwork with an additional per-project switch. |

The 2.9 announcement also describes Workshop review for new and updated
items. Treat every import and update as untrusted. A [2020 developer
reply](https://steamcommunity.com/app/431960/discussions/2/1738886607259685124/)
describes local IP access at that time. The current documentation does not
establish current LAN access, exact cross-origin behavior, or a per-domain
permission flow. Do not assume parity on those points.

## Kinetic Lyrics experiment

[Kinetic Lyrics](https://steamcommunity.com/sharedfiles/filedetails/?id=3837239839)
uses the media callbacks to learn the track. Its own JavaScript requests synced
lyrics. The inspected version tries LRCLIB, NetEase and KuGou in Auto mode,
then ranks results. Deezer and optional Last.fm requests serve other features.
KuGou's cleartext fallback should stay blocked. The LRCLIB path accepts both
line timing and a word-timed `lyricsfile` field.

A standalone macOS WKWebView experiment used an unchanged copy of the HTML,
the [renderer’s](../Sources/Keira/Services/WebWallpaperRenderer.swift)
bootstrap, isolation script and content rules, and synthetic Music-style
events for a 134-second track. No player was controlled. The test window
was separate from the desktop app.

| Run | Observation |
| --- | --- |
| Offline control | The title appeared. The wallpaper reported no synced lyrics and stored zero lines. |
| Saved response | A document-start fetch adapter answered the exact search for that track from a native reply handler. The wallpaper accepted 17 lines with word timing. |
| Live native lookup | One HTTPS request to LRCLIB returned one exact artist/title match after filtering. Two identical page requests reused the result. With the other providers blocked, the page reported word sync. Rendered frames at 31, 36 and 45 seconds showed different words and active line indices 4, 5 and 7. |

This proves the data path for one track and one wallpaper version. It does
not measure sync accuracy against audible playback. The probe recognized a
single query and supplied no general network interface. This initial experiment preceded the implementation of the permission store and transport.
