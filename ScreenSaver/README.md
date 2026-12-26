# Keira screen saver

`Keira.saver` is a macOS screen saver built with Apple's public
`ScreenSaverView` API. macOS loads it in its own window.

- **Images** use the display resolution and the selected Fill, Fit, Stretch or
  Center mode.
- **Videos** loop without sound. If playback fails, the saver shows a still
  extracted from the video or the wallpaper’s preview.
- **Scenes and web wallpapers** use a snapshot from the renderer or WebKit.
  If the snapshot fails, Keira tries the project’s preview image. The saver
  never executes wallpaper scripts or loads project code.

For live scenes on the Lock Screen, see the separate
[experimental wallpaper extension](../NativeWallpaperExtension/README.md).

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

When upgrading, Keira migrates the previous handoff file and keeps a
read-only fallback if it cannot move the file. The saver installs at
`~/Library/Screen Savers/Keira.saver`. On case-sensitive volumes, Keira
preserves an existing uppercase filename so macOS can still find it.

A video handoff looks like this.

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

For scenes and web wallpapers, the app writes `kind: "image"` and points
`sourcePath` to the still image. For video, the optional `fallbackSourcePath`
points to an extracted frame or, if extraction fails, the authored preview.
Older saver builds ignore this field.

The parser rejects relative paths, unknown kinds, unknown scaling modes,
unsupported schema versions, symlinked or non-regular
handoff files, and documents larger than 64 KiB. The app rejects symlinked or
non-regular media sources and writes the handoff atomically with mode `0600`.
The saver rechecks the media source before loading it. It never executes
content described by the file.

The [Mac app writer](../Sources/Keira/Services/ScreenSaverHandoffWriter.swift)
publishes the handoff after a wallpaper change. The
[standalone writer](Integration/ScreenSaverHandoffWriter.swift) implements
the same file format for independent integrations.

## System wallpaper synchronization

[SystemWallpaperSynchronizer](../Sources/Keira/Services/SystemWallpaperSynchronizer.swift)
uses `NSWorkspace.setDesktopImageURL` to set a static image on each display.
This is the image you see behind the menu bar and during Spaces transitions.
For video and animated projects, Keira prefers a full-resolution frame over
the project's preview image.

The standalone saver targets macOS 14 or later. Keira for Mac requires
macOS 26 or later. Select the saver in System Settings for image and video
playback. When a native wallpaper provider is active, Keira avoids replacing
that selection with a static desktop image.

## Experimental wallpaper extension

The [wallpaper extension](../NativeWallpaperExtension/README.md) uses private
macOS APIs. It can present live scenes using frames from the bundled renderer.
If the connection fails, it falls back to a still. This integration can break
after an OS update and is unsuitable for the Mac App Store. See the
[Lock Screen bridge](../docs/SCENE_LOCKSCREEN_BRIDGE.md) for the rendering
and fallback behavior.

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
