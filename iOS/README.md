# Keira for iOS

**In development for iOS 26 and iPadOS 26 or later.** The companion has no public download yet. For desktop imports, use a [Debug build of Keira for Mac](../docs/DEVELOPMENT.md).
The Mac release has no pairing service.

The player fills the device screen. Wallpaper Studio starts with a centered portrait crop. Choose **Free** to reframe the subject, or **Fit** to keep the full landscape image in view.

Keira for iOS is the mobile companion to Keira Desktop. Home, public Discover,
the on-device Library, preview, depth, export, and Shortcuts remain available
without an active desktop connection. Pairing adds a second library source:
wallpapers available to import from Keira Desktop. Trending, recent, top-rated,
paginated search, and exact-ID lookup select projects; the paired desktop renders
each import request with the full Keira engine and sends a mobile-ready result
directly to the iPhone.

The application is designed with the iOS 27 navigation and prominent-tab APIs,
public Liquid Glass materials, and a compatibility path back to iOS 26. It uses
bundle identifier `com.keiraengine.keira.ios` and URL scheme `keira`.
On upgrade, Keira renames the previous Application Support directory in place
to keep the library and pending exports together. If two folders already
exist, it uses the current one and leaves both intact.

## Mobile compatibility

| Wallpaper type | iOS behavior |
| --- | --- |
| Image | Native full-screen playback, Vision subject separation, motion/drag parallax, live crop preview, and still/experimental depth-aware HEIC export |
| Video | Bounded native muted/unmuted loop, original-video export, and a live-cropped three-second H.264 paired Live Photo export |
| Web | Validated artwork/depth preview in Release; bounded local WKWebView runtime only in Debug/internal builds |
| Scene | Validated authored preview, interactive depth treatment, and still/depth export; no in-process Scene runtime |
| Application | Blocked and never executed |

The scene renderer runs in a separate process on macOS. The companion
receives ordinary media from its paired desktop and never embeds the helper.

## Paired discovery and acquisition

Discover fetches a bounded public Wallpaper Engine Workshop browse page from
`steamcommunity.com`, extracts only canonical numeric item IDs, and batch
validates their metadata through Steam's public details endpoint. Responses are
redirect-free, byte-bounded, correlated to app `431960`, and filtered for ban,
visibility, and content rating before entering the UI.

Discover and Library share desktop-aligned include/exclude facets for wallpaper
type, age rating, genre, features, and resolution. Library additionally filters
favorites and source, while Discover forwards Workshop-compatible selections to
Steam's public browse page and validates them again against the returned metadata.

The primary Get action sends the selected ID to the paired desktop. The desktop
uses an isolated background rendition path—never the active wallpaper session—
to render Image, Video, Web, or Scene content to the iPhone canvas. The phone
then performs its bounded, SHA-256-verified, atomic install. Transfer progress
is shown in one persistent activity bar above the tab bar.

That installed phone canvas is only the offline fallback for later cropping.
When Wallpaper Studio opens and the paired Mac is reachable, iOS requests a
fresh desktop-shaped full-scene JPEG and uses it for both the live drag/pinch
preview and the final still or depth export. The source remains bounded and in
memory; Scene/Web packages are not copied to or executed on iOS. A clear status
card identifies whether Studio has the full desktop scene or is limited to the
previously installed portrait.

Steam's public metadata currently exposes no payload URL for modern Wallpaper
Engine project folders. Steam's supported installation path requires its desktop
client, and Wallpaper Engine documents the same technical/legal mobile limit.
Keira therefore never labels a public preview as the animated project and does
not collect Steam passwords, cookies, or account sessions.

## Optional desktop pairing for new imports

Pairing is only needed to import from a desktop. You can browse, preview and
export existing wallpapers offline. In the Mac Debug build, open **Settings →
iPhone & iPad** and enable **Allow pairing on this network**. On the device,
open the desktop import settings and either scan the QR code
shown by the desktop app or select the desktop discovered over Bonjour. Scanning
performs a single authenticated verification and then stores the token in the
device-only Keychain. Nearby discovery advertises only protocol version, Steam
App ID, and an optional display name, so selecting a nearby host still requires
the QR code or manually supplied token. No user needs to launch Node, Terminal,
or a separate bridge process.

The in-app camera scanner verifies a QR invite immediately because the user has
explicitly entered the Scan flow. A `keira://pair` link opened by another app is
handled more cautiously: Keira opens Desktop Sync and prefills the validated
desktop name, address, and private credential, but does not connect, persist, or
replace an existing pairing until the user reviews the target and taps **Verify
& Pair**. The credential is never displayed or logged.

The QR contract is
`keira://pair?v=1&url=<percent-encoded-base-URL>&token=<percent-encoded-token>&name=<optional-name>`.
The iOS parser rejects unknown or duplicate fields, validates the endpoint and
credential, and verifies the authenticated v1/app `431960` manifest before it
persists either value. Bonjour browses `_keira._tcp`; its TXT record accepts
`v=1`, `appId=431960`, and optional `name`, but never a credential.

For a complete project, the iOS app can submit a decimal Workshop ID, link,
`keira://` deep link, or App Intent to a paired Companion. The user subscribes
through Steam (or explicitly supplies an optional Steam Web API key for the
experimental one-item request); Steam downloads the project; the Companion
exposes it only after completion. iOS stages every regular file, enforces
size/count/path limits, verifies SHA-256, refetches the manifest, parses the
project, and atomically installs it.

The optional Companion works on Windows and macOS. It never receives a Steam password,
session cookie, or API key, and Keira does not operate a content relay.
On Windows, the authenticated Steam client can populate Wallpaper Engine's
Workshop catalog normally. On macOS, pairing alone is not an acquisition
mechanism: first use desktop Keira's experimental Steam-console workflow to
select Windows content and install/validate app `431960`, as documented in the
root README. That workaround was verified locally but is undocumented and can
stop working; use a Windows Steam host when it does. The Companion request queue
does not run SteamCMD or bypass Steam ownership.
Re-downloadable Workshop payloads are excluded from device backups. Generated
export intermediates are also excluded and pruned before each new export.
Plain HTTP pairing is restricted to localhost, `.local`, private LAN, IPv6 ULA,
and Tailscale's `100.64.0.0/10` overlay address range. It must be used only on a
trusted LAN or encrypted Tailscale path. HTTPS is required for public, routed,
shared, or otherwise untrusted networks because checksums do not provide
confidentiality or authenticate an HTTP peer.

Complete-project desktop transfers currently use a foreground `URLSession`. Keep Keira open for large
items; if iOS suspends the app or the LAN connection fails, the current file is
retried from the beginning. The 8 GiB per-file and 12 GiB per-item bounds are
adversarial safety ceilings, not recommended mobile transfer sizes. Persisted
background/range resume remains future protocol work.

## System wallpaper boundary

iOS 27 has no public Wallpaper framework, wallpaper setter, or third-party
PosterBoard provider extension point. A normal app also cannot keep WebKit,
Metal, or AVFoundation rendering behind the Home or Lock Screen after it is
suspended. Keira's supported system workflow is therefore:

- save a still, depth-aware HEIC candidate, video, or paired Live Photo through
  PhotoKit;
- or render the current Wallpaper Studio crop into Keira's private Shortcuts
  handoff and run a user-approved Shortcut that ends in Apple's Set Wallpaper
  Photo action;
- explain the format's limits and open the system workflow for the user;
- let the user confirm or refine Keira's baked-in crop, clock treatment, Depth
  Effect, Spatial Scene, and final Home/Lock Screen assignment in Apple's editor.

Debug/internal builds can opt into a Settings handoff that uses only the
undocumented `App-prefs:root=Wallpaper` URL. The symbol and UI are compiled out
of Release builds. It never writes SpringBoard or PosterBoard databases. Private
PosterKit provider APIs require Apple-only entitlements and are not included.

Keira's in-app depth preview uses Vision foreground-instance masks to place the
foreground and background layers, then responds to touch and
device motion. The same validated subject mask now drives the interactive
layers and the HEIC disparity map. Keira removes the subject from its generated
background approximation before moving the foreground, avoiding the duplicate
subject/ghosting produced by moving two copies of the original still. Image I/O
output is normalized through `AVDepthData`, reopened, decoded, and checked for a
readable auxiliary disparity resource before Photos receives it.

Wallpaper Studio previews its phone-shaped export canvas before rendering. Fill,
Fit, Stretch, Center, and Free modes match the desktop presentation vocabulary;
Free supports direct drag, pinch, and precise zoom adjustment. For paired
imports, the preview can be backed by an on-demand uncropped frame rendered by
the Mac, so off-center desktop pixels remain available before export. The chosen
frame is baked into still, depth-aware HEIC, and paired Live Photo exports. Original
video export remains byte-for-byte uncropped, and Apple's wallpaper editor can
still apply an additional system crop during final assignment.

This mobile layering is a deterministic Vision fallback. Wallpaper Engine
Scene depth and Web mouse-parallax code are runtime behavior, and a static
preview does not expose their authored 3D layers. Keira therefore does not claim
to reconstruct those layers exactly on iPhone; a future creator/publisher
sidecar format would be required to carry authored foreground, background, and
depth assets across platforms. iOS independently decides whether a particular
crop is eligible for Depth Effect or Spatial Scene, so the UI calls the HEIC an
experimental candidate rather than promising system eligibility.

After a successful Photos save, Wallpaper Studio immediately presents a
dedicated system-wallpaper handoff. It explains Settings → Wallpaper → Add New
Wallpaper, documents the format-specific Depth Effect or Live Photo control,
links to Shortcuts, and offers sharing as a separate file operation. Release
builds never claim that the share sheet sets wallpaper or invoke a private
Wallpaper Settings URL.

The Get Keira Wallpaper App Intent renders a selected library item to the same
phone-sized JPEG canvas used by Wallpaper Studio and returns it as an
`IntentFile`; it is intended for scheduled or Focus-based Personal Automations.
Get Latest Keira Export instead returns the exact crop most recently prepared by
Wallpaper Studio's Set with Shortcuts button. That image lives in a validated,
private, backup-excluded handoff file and does not require Photos access.

To set up **Set with Shortcuts**, prepare a crop in Wallpaper Studio or open
**Settings → Set Up Wallpaper Shortcut**.

1. Tap **Create Shortcut** and name it **Set Keira Wallpaper**.
2. Add **Get Latest Keira Export**. Pass its output to Apple's **Set Wallpaper
   Photo** action and choose which screen to update.
3. Save it and return to Keira to confirm. If you started in Wallpaper Studio,
   confirming also runs the shortcut for the prepared crop.

Later exports [run the shortcut by name](https://support.apple.com/guide/shortcuts/apd624386f42/ios).
The Get Latest Keira Export action returns only its `IntentFile`. Apple's
wallpaper action may still ask for confirmation. If you remove the shortcut,
use the same setup steps in Settings to recreate it.

The App Intent identifiers changed during pre-release development. In existing
shortcuts and automations, replace the old Keira actions with their current
versions. For the shortcut above, check its name and confirm setup again.

Apple references:

- [Create a custom Lock Screen](https://support.apple.com/guide/iphone/create-a-custom-lock-screen-iph4d0e6c351/ios)
- [Set a Live Photo as Lock Screen wallpaper](https://support.apple.com/en-us/120734)
- [PHAssetCreationRequest](https://developer.apple.com/documentation/photos/phassetcreationrequest)
- [Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/liquid-glass)

## Build and validate

Requirements are a full Xcode 27 installation and the iOS 27 SDK. The project
deploys to iOS 26 or newer and has a checked-in shared scheme:

```sh
./script/build_ios.sh
```

That command runs the portable `KeiraCore` Swift package tests, compiles the app
and unit-test bundle for a generic simulator, and compiles the app for a generic
device without signing. To run UI or unit tests, install an iOS simulator
runtime in Xcode Settings → Components, select a device, and run the
`KeiraiOS` scheme.

Focused commands:

```sh
swift test --package-path iOS
xcodebuild -project iOS/KeiraiOS.xcodeproj -scheme KeiraiOS \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The portable models, manifest parser, identifier parser, credential validation,
and Companion client live under `iOS/Sources/Core`. UIKit, SwiftUI, AVKit,
WebKit, Vision, PhotoKit, and App Intents integration stay in the application
target.
