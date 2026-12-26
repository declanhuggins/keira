# iOS companion architecture

The companion is in development with no release date yet. This document covers
the source target and the [Debug pairing service](COMPANION_PAIRING.md).

Keira's mobile boundary is a discovery, local-library, preview, depth, and
export studio with optional imports from Keira Desktop. It is not an iOS
SpringBoard wallpaper provider. This distinction follows both the iOS 27 SDK
surface and the background-execution model.

## Information architecture

- **Home** resumes the last preview the person explicitly opened and shows
  recent on-device items. It never claims that Keira knows the active iOS
  wallpaper.
- **Discover** browses validated public Workshop metadata. Importing a complete
  project requires pairing, but browsing does not.
- **Library / On This iPhone** contains verified mobile renditions already
  stored by Keira and remains useful offline. A confirmed delete action removes
  only that contained local project; a desktop copy remains independently
  available for re-import.
- **Library / Available from Desktop** is a distinct remote catalog. Downloading
  from it creates an on-device library item; it does not change the desktop's
  active wallpaper.
- **Settings / Shortcuts Automation** exposes Keira's image-producing App
  Shortcut and explains how to pass that output into Apple's wallpaper action.

The app has no `currentWallpaper` domain state. It may retain a last-previewed
identifier as navigation history, but a preview is not playback behind
SpringBoard and is not evidence of the system's selected Lock or Home Screen.

## Components

- `iOS/Sources/Core` contains portable Workshop identifiers, bounded public
  browse/search and metadata validation, safe project parsing, composite
  local-library scanning, Companion protocol models, a bounded selective
  downloader, and credential validation.
- `iOS/Sources/App` owns observable application state, routing, persistence,
  deep links, and the narrow App Intents used for image output, import, and
  opening Wallpaper Studio.
- `iOS/Sources/Features` provides Home, Discover, Library, exact-ID import,
  Pairing, Playback, Export, and Settings surfaces.
- `iOS/Sources/Platform` isolates AVFoundation looping/Live Photo authoring,
  PhotoKit writes, internal WebKit containment, Vision depth layers, HEIC
  auxiliary data, Core Motion, and Debug-only private experiments.
- `Companion/` owns the optional authenticated desktop request queue and exposes only
  Steam-completed Workshop snapshots.

## Paired source

Discover reads bounded public browse HTML from the exact Steam Community origin,
extracts only canonical `sharedfiles/filedetails/?id=` identifiers, then batches
them through the public Steam details endpoint. It preserves result order,
deduplicates IDs, caps pages and search input, rejects redirects and origin
changes, and validates app ID, visibility, ban state, metadata sizes, and rating.

Get requires the paired desktop. Steam exposes no supported direct iOS download
URL for the protected multi-file project, so Keira Desktop obtains the
user-owned project and creates the mobile rendition on demand. The iPhone never
promotes catalog artwork into a wallpaper payload.

Downloaded content is untrusted. Companion manifests and files have bounded
counts and byte sizes; every relative path is decoded and contained; symlinks,
non-regular files, redirects, origin changes, duplicate canonical paths,
SHA-256 mismatches, and manifest changes during transfer are rejected. Each
item is parsed in a private staging directory before an atomic library swap.
Application projects are rejected. Re-downloadable payloads and generated
exports are excluded from backups. Each export receives an isolated session
directory so a Photos save, share sheet, and App Intent cannot invalidate one
another's files. Old sessions are pruned by age and a small retention cap.

The native Mac host builds a phone rendition only after the person requests one
on iPhone. Every supported type goes through a source-backed desktop render:
Image reads the full original, Video decodes the original movie, Web runs in a
phone-shaped local WebKit renderer, and Scene launches a temporary portrait
surface in the separately licensed Keira Scene helper. The GPU/compositor result
is normalized to the iPhone canvas and only that small synthesized project is
transferred. An authored or Workshop preview may be shown as catalog artwork,
but it is never accepted as the prepared wallpaper. A failed engine render
fails the request instead of silently degrading to a preview.

The installed portrait is not the crop source when the paired Mac is reachable.
Opening Wallpaper Studio requests a separate desktop-shaped representative
frame from `POST /v1/renditions/preview`. Image and Video use their full source
frame; Web and Scene use isolated desktop-sized engine surfaces. iOS keeps this
bounded JPEG in memory, shows pan/zoom changes immediately, and applies the same
crop to the final still or depth export. This restores pixels to the left and
right of the initial phone rendition without transferring a Scene package or
running desktop wallpaper code on iOS. If the host lacks the optional endpoint
or is offline, Studio explicitly identifies the installed portrait fallback as
limited.

Mobile rendition work is serialized through a dedicated background rendition
path. It never reuses the active desktop wallpaper session, changes the selected
project, or activates the Keira window. macOS Notification Center reports
validated request receipt, actual rendering, Steam waiting, 25-percent transfer
milestones, completion, and failure. These stages update one notification per
item, and duplicate final byte callbacks cannot repeat the completion alert.
Settings → iPhone & iPad shows the macOS authorization state and provides Enable
Notifications and Send Test Notification controls. The iPhone presents the same
lifecycle in one standard activity bar rather than duplicating progress on
cards, details, and floating overlays.

## Required desktop request protocol

With pairing enabled, a Debug build of Keira for Mac starts the service,
advertises `_keira._tcp` on the local network and presents a pairing QR code.
The iOS pairing sheet supports three methods.

1. QR scan with the public AVFoundation metadata API. Camera access is requested
   contextually; no frame is captured or retained.
2. Bonjour discovery through Network.framework. TXT is limited to `v=1`,
   `appId=431960`, and optional `name`; a token in TXT invalidates the service.
   Discovery supplies an address only and never authenticates a device. The
   phone prefers the private numeric address already resolved by Bonjour so a
   VPN or private-DNS configuration cannot break a second `.local` lookup.
3. Manual URL and token entry for HTTPS, trusted LAN addresses, and Tailscale.
   Keira Desktop can also generate a complete pairing QR code for every listed
   LAN or Tailscale address, so the person does not need to type either value.

The QR value is
`keira://pair?v=1&url=<percent-encoded-base-URL>&token=<percent-encoded-bearer-token>&name=<optional-display-name>`.
The parser rejects duplicate, unknown, missing, oversized, or incompatible
fields. iOS fetches and validates the bearer-authenticated v1 manifest for app
`431960` before storing the normalized address in preferences and the token in
the device-only, non-synchronizing Keychain.

Invite provenance controls the next step. A code read inside Keira's explicit
camera-scanning flow begins verification immediately. The same contract opened
as an external `keira://pair` URL is prefill-only: Desktop Sync displays the
desktop name and address (and warns before replacing a saved host), keeps the
credential concealed, and requires an explicit **Verify & Pair** tap. Merely
opening an external link never contacts the host or changes stored credentials.

The iOS app submits exactly one numeric string:

```http
POST /v1/requests
Authorization: Bearer <pairing-token>
Content-Type: application/json

{"itemId":"1234567890"}
```

Wallpaper Studio can submit the same strictly validated body to the optional
crop-source endpoint:

```http
POST /v1/renditions/preview
Authorization: Bearer <pairing-token>
Content-Type: application/json
Accept: image/jpeg

{"itemId":"1234567890"}
```

The native Mac responds with a non-cacheable JPEG no larger than 12 MiB. Work
is serialized with normal mobile rendition work and does not alter the selected
desktop wallpaper or publish the frame into the transfer manifest.

The Companion returns a canonical Workshop URL and an `available` flag. It
stores requests in a private bounded file, coordinates concurrent Companion
processes, and prunes completed entries when capacity is needed. A request is a
handoff, not a downloader. Steam remains responsible for subscription,
ownership, manifests, and content transfer to the desktop installation.

On Windows, the authenticated Steam client can populate app `431960` normally.
On macOS, the user must first prepare Steam with desktop Keira's experimental
forced-Windows content workflow documented in the root README. The request
queue cannot make an unprepared Mac download Wallpaper Engine content, and the
undocumented setup can stop working; a Windows Steam host remains the reliable
fallback.

The iOS client accepts HTTPS endpoints and token-authenticated HTTP only for
localhost, `.local`, private-LAN addresses, IPv6 ULA/link-local addresses, and
Tailscale's `100.64.0.0/10` overlay. Tokens and the optional Steam Web API key
live in the device-only, non-synchronizing Keychain. The Steam key is sent only
to `api.steampowered.com` and never to the Companion.

The iOS target declares explicit ATS exceptions for those private IPv4, IPv6,
link-local, loopback, and Tailscale CIDR ranges. It does not disable ATS for
public HTTP. Desktop pairing settings can also generate a QR for a custom HTTPS
address such as a Tailscale `*.ts.net` name exposed through Tailscale Serve.

Plain LAN HTTP provides no confidentiality or server authenticity: a hostile
network can observe the bearer token and replace both bytes and an unkeyed
digest. It is therefore restricted to private addresses and presented as a
trusted-network mode. Use HTTPS for any routed, shared, or otherwise untrusted
network. SHA-256 protects snapshot consistency and accidental corruption; it
does not turn HTTP into TLS.

The current iOS transfer implementation is foreground-only. It exposes a
persistent bottom transfer accessory plus per-item progress, while the Mac
shows the same whole-rendition progress in its main window and pairing
settings. It safely removes interrupted staging data, but a suspended
or failed transfer restarts its current file. The large protocol byte limits are
safety ceilings rather than a promise of background multi-gigabyte resume.

## Wallpaper and depth capabilities

Public iOS APIs support PhotoKit import, Live Photo resources, in-app media
playback, Vision segmentation, auxiliary depth data, and Shortcuts/App Intents.
They do not expose a system wallpaper setter, a PosterBoard provider extension,
clock-layer control, a way to force Depth Effect or Spatial Scene eligibility,
or persistent rendering behind SpringBoard.

Private frameworks visible on the system include PosterKit, PosterBoard,
PosterBoardServices, PosterLegibilityKit, and PhotosPosterUI. Their provider
extension point is explicitly non-public and depends on restricted Apple
entitlements. Dynamically locating classes such as wallpaper publishers or
depth configuration objects does not bypass provisioning. Keira therefore does
not ship those calls in its normal target. An opt-in Settings URL experiment is
available only in Debug/internal builds and is compiled out of Release builds.

The depth interaction is useful independently of system eligibility:

1. Vision isolates foreground instances.
2. Keira expands the mask and replaces the subject region with a bounded
   background approximation, instead of leaving a second copy behind it.
3. The isolated transparent subject becomes the foreground layer.
4. Touch and Core Motion move foreground/background layers at different rates.
5. The same subject mask becomes the HEIC disparity map; `AVDepthData`
   normalizes it and Keira reopens the output to verify both image and auxiliary
   data before importing it through PhotoKit.

iOS may ignore that auxiliary map and run its own segmentation. Product copy
must say depth-ready candidate, never guaranteed Depth Effect. Likewise, an
iOS 27 Spatial Scene is system-generated for qualifying images and cannot be
forced by writing a stereo/spatial HEIC.

Scene camera depth and Web mouse-parallax are authored runtime behavior. Their
static previews do not contain a portable layer graph, and iOS does not run the
desktop Scene helper. The generated Vision layers therefore provide consistent
mobile parallax but are not presented as an exact reconstruction. When the Mac
has rendered the project, Desktop Sync uses that full composition as the source
for the mobile depth treatment instead of copying an arbitrary Scene package.
Exact
cross-platform layering requires a future bounded sidecar contract carrying
creator-authorized foreground, background, and depth assets.

Saving is followed immediately by an explicit system-wallpaper handoff. Keira
shows the Settings → Wallpaper steps, explains the editor control relevant to a
Depth HEIC or Live Photo, offers the public share sheet for file handoff, and
links to Shortcuts for future automation. The share sheet is not presented as a
wallpaper setter. Apple's editor still owns the final crop, clock, Lock Screen,
Home Screen, and effect eligibility.

Ordinary still projects default to the dependable JPEG path. Depth HEIC remains
an explicit experimental choice because a wallpaper without a usable foreground
subject cannot produce that format. The shared export coordinator renders the
same phone-sized crop for the UI and for `Get Keira Wallpaper`; Shortcuts never
receives the uncropped Workshop preview or source file.

The public App Intent returns an `IntentFile` containing that rendered JPEG. A
person can add Apple's wallpaper action after it in the Shortcuts editor and can
then place the completed Shortcut in a Personal Automation. Third-party apps
cannot silently create that automation or bypass confirmations Apple requires,
and the public iOS SDK has no direct SpringBoard wallpaper setter.

## Live Photo export

Video projects can become a three-second paired Live Photo. Keira rejects
oversized or undecodable source tracks, creates a bounded JPEG carrying the
asset identifier, transcodes the clip to a bounded H.264 movie with matching
QuickTime content-identifier metadata, writes the timed
`com.apple.quicktime.still-image-time` metadata track, and imports the photo and
`.pairedVideo` together through PhotoKit using add-only library access. Keira
does not request read/write access merely to toggle the Photos asset's video
component. The system and user retain control of eligibility and playback.

## Licensing boundary

The iOS application is MIT licensed. It receives a bounded portrait frame
from the paired desktop. The renderer executable stays on the Mac.
