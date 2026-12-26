# Keira screen saver

`Keira.saver` is the public-API foundation for showing a Keira
wallpaper in macOS's system-owned screen saver and lock-screen surface. It is a
loadable `ScreenSaverView` bundle, not a desktop-window overlay.

Current support is intentionally bounded by what the system-owned host can run
safely:

- Image wallpapers: decoded once with ImageIO, downsampled for the target
  display, and presented with Keira's Fill, Fit, Stretch, or Center mode.
- Video wallpapers: hardware-supported AVFoundation playback through an
  `AVPlayerLayer`, muted and continuously looped by `AVPlayerLooper`. Keira
  extracts a bounded native-resolution poster before handoff; the authored
  preview is the validated last resort. If playback fails or never produces a
  displayable first frame, the saver stops the wedged decoder and retains that
  poster instead of leaving a black or permanently loading surface.
- Scene and Web wallpapers: the app hands off a validated display-resolution
  renderer/WebKit snapshot when available, then the authored preview. If neither
  is decodable, Keira creates a restrained static fallback. Project HTML, Scene
  packages, scripts, shaders, and the external provider are never loaded by the
  screen-saver host.

This public saver path does not execute live Scene/Web content. On macOS 26 and
later the containing app can additionally register Keira's private native
wallpaper extension. That separate WallpaperAgent path supports pictures,
videos, and a live remote Scene context from the patched provider, while this
module remains the supported fallback. See `docs/SCENE_LOCKSCREEN_BRIDGE.md`.

The screen saver sets a one-second no-op animation interval because the static
image needs no frame callbacks and AVFoundation schedules video frames itself.
It releases the decoder, queue, looper, and layer when macOS calls
`stopAnimation()`.

## Build and verify

```sh
./ScreenSaver/script/build.sh
```

The build runs the strict handoff parser tests, creates a universal `arm64` and
`x86_64` bundle, validates its property list and signature, then loads the
bundle and verifies that its principal class is a `ScreenSaverView` subclass.
The result is `ScreenSaver/dist/Keira.saver`.

To copy a development build into the per-user screen saver directory:

```sh
./ScreenSaver/script/build.sh --install
```

The user still selects Keira in macOS System Settings. Lock Screen settings
control when the selected screen saver starts and when a password is required.

## Handoff contract

The module reads the canonical handoff written by the app:

`~/Library/Application Support/Keira/ScreenSaver/active-wallpaper.json`

The app moves the former handoff into this location and rewrites an imported
wallpaper source path when necessary. If a storage conflict prevents the move,
the former handoff path remains a read-only fallback; it cannot shadow the
Keira file. New installations and updates on case-insensitive volumes use
`~/Library/Screen Savers/Keira.saver`. If macOS remembers the uppercase
filename, Keira checks that both paths identify the same screen saver.
On a case-sensitive volume, an existing uppercase installation keeps its
original path so the saved selection still works.

Example:

```json
{
  "kind" : "video",
  "scaling" : "fill",
  "schemaVersion" : 1,
  "sourcePath" : "/absolute/path/to/wallpaper.mp4",
  "fallbackSourcePath" : "/absolute/path/to/preview.jpg",
  "updatedAt" : "2026-07-15T16:20:00Z"
}
```

For a Scene or Web project, `kind` is deliberately flattened to `image` and
`sourcePath` names only the validated static representation. This keeps the
schema-v1 contract compatible and prevents the saver from treating a preview
as live Scene/Web playback. Schema v2 remains reserved for the separately
designed authenticated shared-texture bridge.

Video handoffs may carry the optional schema-v1 `fallbackSourcePath`. The app
prefers its regular, non-symlinked, fully decoded native-resolution extracted
frame and otherwise uses the validated authored preview; the saver validates it
again before use. Older saver builds ignore the optional key, so this does not
change the handoff schema version.

The parser rejects relative paths, unknown kinds, unknown scaling modes,
unsupported schema versions, symlinked or non-regular
handoff files, and documents larger than 64 KiB. The app rejects symlinked or
non-regular media sources and writes the handoff atomically with mode `0600`.
The saver rechecks the media source before loading it. It never executes
content described by the file.
The app-side, copy-ready writer is in
`Integration/ScreenSaverHandoffWriter.swift`.

After a wallpaper was successfully applied, the Keira integration should call:

```swift
let synchronizer = SystemWallpaperSynchronizer()
let screenSaverHandoff = ScreenSaverHandoffWriter()
let representativeImageURL: URL?

switch project.kind {
case .scene, .web:
    representativeImageURL = try await synchronizer.representativeImageURL(for: project)
case .image, .video:
    representativeImageURL = nil
case .application, .unknown:
    representativeImageURL = nil
}

try screenSaverHandoff.write(
    project: project,
    scaling: settings.scaling,
    representativeImageURL: representativeImageURL
)
```

Application and unknown projects should clear the handoff rather than leaving
stale secure-screen content.

## System wallpaper synchronization

`SystemWallpaperSynchronizer.sync(project:scaling:)` uses AppKit's public
`NSWorkspace.setDesktopImageURL` API for every attached display. Image projects
use their source directly, Video projects use an AVFoundation-extracted cached
frame (or their validated full-quality authored preview when extraction is not
supported), Scene projects use the bundled renderer's GPU-completed,
display-resolution first frame when available, and Web projects use a bounded
WebKit snapshot. Authored previews remain the validated last resort. This keeps
the macOS-owned wallpaper visually aligned behind
Keira's transparent menu bar, during Spaces transitions, and behind system UI
where a desktop-level live window cannot appear.

On macOS 14–25, live image/video secure-screen behavior requires this saver to
be installed and selected; Scene/Web remain static. On macOS 26+, the optional
private extension can instead make WallpaperAgent own the picture/video/Scene
surface directly after the user selects a Keira item once in Wallpaper Settings
and enables Show as Screen Saver. System-image synchronization supplies the
full-quality fallback whenever no current-process native desktop context is
live; it does not run behind a live selected provider because `NSWorkspace`
would evict it.

### macOS 26 private native extension

Keira isolates the experimental native Lock Screen integration in a separate
provider. It uses undocumented system contracts.

- a `com.apple.wallpaper` ExtensionKit extension dynamically uses the private
  WallpaperExtensionKit and remote Core Animation context contract;
- the app publishes validated local media and catalog thumbnails into the
  extension container, then opens Wallpaper Settings for the one-time
  user-owned provider selection;
- picture and video render in WallpaperAgent itself; and
- the amended external Scene provider can publish a token-matched remote
  `CAContext` after its first frame, with a static preview on failure.

This is not a public Apple API or an App Store-compatible integration. It may
break after an OS update and must be revalidated for each supported release.
The app does not mutate or restart WallpaperAgent and keeps this public saver as
a fallback. A single Scene provider context has not yet
been proven to remain live simultaneously across several displays/Spaces.
Details and provenance are in `docs/SCENE_LOCKSCREEN_BRIDGE.md` and
`NativeWallpaperExtension/`.

## Public API basis

- Apple's [Screen Saver framework](https://developer.apple.com/documentation/screensaver)
  describes the system lifecycle and requires native `arm64` and `x86_64`
  support for compatibility.
- [`ScreenSaverView`](https://developer.apple.com/documentation/screensaver/screensaverview)
  is the supported view that macOS instantiates and places in its own window.
- [`AVPlayerLooper`](https://developer.apple.com/documentation/avfoundation/avplayerlooper)
  manages continuous playback of a local video item.
- [`NSWorkspace`](https://developer.apple.com/documentation/appkit/nsworkspace)
  provides the supported API for setting a per-display static desktop image.
- Apple's [Lock Screen settings guide](https://support.apple.com/guide/mac-help/change-lock-screen-settings-on-mac-mh11784/mac)
  explains the relationship between screen saver timing and the secure screen.
