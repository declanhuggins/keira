# Web wallpaper network access

Research and design proposal, 16 December 2026. The shipping behavior described in
[Compatibility](COMPATIBILITY.md#web-runtime-boundary) remains unchanged.

## Recommendation

Keep Web projects offline. Let users enable **Synced lyrics** for one wallpaper.
Keira can look up the current track and supply the result in the format the
wallpaper already expects. The wallpaper still controls typography, timing,
animations and provider selection. Keira controls what leaves the Mac.

An exception for an entire domain would let wallpaper code choose what to put
in a query, even with HTTPS and GET only. That matters when the same page can
see media metadata, property values, user-selected assets and audio spectra.
Cross-origin response restrictions alone do not prevent sending data.

## Windows baseline

The comparison covers Workshop Web projects. The installed Windows distribution
reports 2.9.50. The evidence below comes from published documentation and
release notes. No Windows runtime traffic was measured.

| Area | Wallpaper Engine | Keira today |
| --- | --- | --- |
| Network | Chromium can request web resources. Creators are encouraged to bundle essential assets. [Environment](https://docs.wallpaperengine.io/en/web/first/environment.html) and [author guidance](https://docs.wallpaperengine.io/en/web/first/gettingstarted.html) | Each wallpaper uses a nonpersistent WKWebView. Rules block HTTP(S), WS(S) and FTP before the page loads. Script-visible worker and real-time transports are restricted. |
| Files | Project files and explicitly selected files or permitted directory contents are readable. Symbolic links are rejected. [File rules](https://docs.wallpaperengine.io/en/web/first/environment.html#loading-local-files) | Keira grants a local read root, staging external selections in a temporary tree. Preserve containment and link checks independently of network policy. |
| Navigation and input | Workshop pages cannot redirect, load frames, open windows, use camera or microphone, or receive keyboard input. Manually opened URLs have different rules. [Environment](https://docs.wallpaperengine.io/en/web/first/environment.html) and [2.9 release notes](https://store.steampowered.com/news/app/431960/view/686398872497422522) | Popups and remote navigation are denied. The navigation delegate accepts file, about, data and blob schemes without requiring a main-frame entry-document match. Tighten this before adding online features. |
| Storage | Local storage persists per display and is shared between wallpapers on that display. [Storage model](https://docs.wallpaperengine.io/en/web/first/environment.html#saving-data) | A fresh [nonpersistent store](https://developer.apple.com/documentation/webkit/wkwebsitedatastore/nonpersistent%28%29) per renderer avoids sharing website data. Keep permission decisions outside JavaScript storage. |
| Music | Media integration is on by default and offers a player blocklist. The documented callbacks supply metadata, art and timing. [Media API](https://docs.wallpaperengine.io/en/web/audio/media.html) | [Playback settings](../Sources/KEIRA/Views/PlaybackSettingsView.swift) opt into Music and Spotify metadata separately from audio response. [The provider](../Sources/KEIRA/Services/WebMediaIntegrationProvider.swift) supplies an empty thumbnail. Album art is a separate issue. |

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
the [renderer’s](../Sources/KEIRA/Services/WebWallpaperRenderer.swift)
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
single query and supplied no general network interface. No production grant
store, transport hardening or other providers were tested.

## Proposed experience

1. Keep browsing, previews, imports, mobile renditions and unattended first
   use offline. For a supported request, show one native inspector row.
   If metadata sharing is off, link to the existing setting and explain why.
2. Offer **Enable synced lyrics** and **Keep offline**. Explain that Keira
   sends the song title and artist to LRCLIB while this wallpaper is active.
   The service also sees the connection's IP address. Show the provider name
   and privacy link. Never show an alert per request, display or song.
3. Remember the decision per installation, verified project identity and
   capability. Keep grants out of presets, profiles and Workshop data.
   Recheck identity when content is replaced. A new provider or broader data
   scope needs a fresh choice. On enable, retry the current song immediately.
   On revoke, cancel work and discard results on all displays.
4. Keep the wallpaper playing if the service fails. Distinguish **Offline**,
   **No timed lyrics**, **Service unavailable** and **Unsupported provider**
   in Keira. Respect an explicit provider choice. Do not silently switch a
   NetEase-only selection to LRCLIB.

## Implementation boundary

- Keep the WebKit deny rules. Pin navigation to the validated local entry
  document, refuse subframes, popups, downloads, file panels and capture
  requests, and check the originating web view, main frame, document and
  current renderer generation on every privileged message, including file
  requests. Revalidate local file containment and symlinks for all load paths.
- Use a small compatibility adapter for supported `fetch` calls. Leave local
  fetch behavior alone. WebKit [reserves HTTPS](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/seturlschemehandler%28_%3Aforurlscheme%3A%29?language=objc).
  Use a [reply handler](https://developer.apple.com/documentation/webkit/wkscriptmessagehandlerwithreply)
  to return the current result. Assume the page can invoke it directly.
  Only native playback state and a valid permission may initiate a lookup.
  Never forward a URL, query, header, credential or request body from the page.
- Build the request from bounded, native title and artist fields. Use a fixed
  HTTPS host, port and path, normal TLS validation, no redirects, no cookies
  or shared credentials, a timeout and a streaming size limit. Validate JSON
  types, lengths and record count. Return only required fields as data.
  Keep listening history, URLs and responses out of logs.
- Check the actual connection destination against nonpublic IPv4 and IPv6
  ranges. A separate DNS precheck cannot guarantee the connected address.
  Verify this property with the chosen transport before shipping. See
  [OWASP request guidance](https://cheatsheetseries.owasp.org/cheatsheets/Server_Side_Request_Forgery_Prevention_Cheat_Sheet.html).
- Coalesce requests across displays and query variants. Match duration locally.
  Keep a small session cache, respect [LRCLIB client identification and
  backoff rules](https://lrclib.net/docs), and drop stale replies on track
  changes, pause, teardown, permission changes or renderer replacement.

## Compatibility beyond lyrics

A read-only sample of 13 locally installed Web projects included a Google
Fonts import and a separate HTTP jQuery reference. Static references do not
prove runtime use. A lyrics adapter cannot satisfy these dependencies.

Prefer local fonts and reviewed, version-matched assets where redistribution
is permitted. Keep remote executable scripts blocked. Treat weather, other
lyrics providers and public data feeds as separate features with explicit
data requirements. Consider a broader online mode only after testing an
isolated network boundary with no inherited local files, media privileges,
browser sessions or LAN access. That mode would have different privacy
tradeoffs and should remain a separate user choice.

Before release, use synthetic fixtures to test denials, direct bridge calls,
unexpected frames, redirects, private destinations, malformed and oversized
responses, provider outages, duplicate requests, song changes, seeks, pause,
revocation, relaunch and multiple displays. Compare representative projects
on Windows and macOS, including a missing-lyrics case and a fully offline
project. Check rendered output and observed destinations independently.
