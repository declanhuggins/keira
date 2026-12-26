<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/keira-dark.svg">
    <img alt="Keira" src="docs/brand/keira-light.svg" width="196">
  </picture>
</p>

<p align="center"><strong>Live wallpapers for Mac</strong><br>
Keira is a free, open-source Mac app for playing your own videos, Apple Aerials and supported Wallpaper Engine projects on your desktop.</p>

<p align="center">
  <a href="https://keiraengine.com/#features">See Keira in action</a> ·
  <a href="https://github.com/declanhuggins/keira/releases">Releases</a> ·
  <a href="docs/MAC_GUIDE.md">Mac guide</a> ·
  <a href="docs/COMPATIBILITY.md">Compatibility</a> ·
  <a href="#support">Support</a>
</p>

## Get Keira

**Apple silicon · macOS 26 or later**

1. Look for the latest signed and notarized download in the [installation guide](https://keiraengine.com/guide/#install) or [GitHub Releases](https://github.com/declanhuggins/keira/releases). Choose the file ending in `-macOS-arm64.zip` under **Assets**. If no release is available yet, you can [build from source](#contributing).
2. Open the ZIP in Finder, drag **Keira.app** into **Applications**, then open Keira.
3. Select an Aerial in the Library. Press **⇧⌘P** to preview it, then close the preview and press **⌘ Return** to apply it.

**Steam is optional.** You can play personal videos, photos and Apple Aerials without it. To download Workshop projects, sign in with the Steam account that owns Wallpaper Engine. [Set up downloads](docs/STEAM_DOWNLOADS.md).

## What you can do

[Explore the Mac app](https://keiraengine.com/#features) through 17 screenshots and 11 short demos. You can also [compare 12 wallpapers with Wallpaper Engine](https://keiraengine.com/#browse). Open the comparison on Hope and turn on **Cursor effects** to watch the same pointer movement on both sides.

- **Play Workshop scenes on Mac.** Keira’s [Swift and Metal renderer](docs/SCENE_RENDERER_COMPONENT.md) reads the project’s layers, materials and animations. Scene playback is opt-in. Some shaders, scripts and effects render differently.
- **Keep a different wallpaper on each display.** Put a collection on your external monitor and keep one wallpaper on your MacBook. Save the layout as a display profile.
- **Rotate your favorites.** Group wallpapers into a collection, choose how long each one plays and skip ahead from the menu bar.
- **Change the scene at sunset.** Pick wallpapers for sunrise, sunset or a switch to Dark Mode in Settings → Automation. You can also switch from Shortcuts.
- **Browse and edit.** Find a creator in Discover, preview a wallpaper in its own window and [edit a local copy](docs/WALLPAPER_EDITOR.md) without changing the Workshop original.
- **Choose when to pause.** Set [playback rules](docs/APPLICATION_RULES.md) for specific apps. Pause motion when windows cover the desktop or when your Mac is on battery power.

See [supported formats](docs/COMPATIBILITY.md) before importing a project. Keira blocks executable Application wallpapers. The experimental Lock Screen extension is separate from the Mac release.

## Support

If a wallpaper is missing, check [Steam downloads](docs/STEAM_DOWNLOADS.md). If playback stops, check the [menu bar and playback rules](docs/MAC_GUIDE.md#menu-bar) before filing a report.

[Search existing issues](https://github.com/declanhuggins/keira/issues) by symptom or Workshop ID. If you can reproduce the problem, choose the form that fits.

| What happened? | Where to go |
| --- | --- |
| One wallpaper looks wrong or fails to load | [Report a wallpaper](https://github.com/declanhuggins/keira/issues/new?template=wallpaper.yml) |
| Something in Keira for Mac or on the website stopped working | [Report a bug](https://github.com/declanhuggins/keira/issues/new?template=bug.yml) |
| You have a suggestion | [Request a feature](https://github.com/declanhuggins/keira/issues/new?template=feature.yml) |
| You found a security or privacy vulnerability | [Report it privately](SECURITY.md) |

Please share a public Workshop link instead of uploading wallpaper files. Remove account details, local paths, pairing codes and tokens from diagnostics.

## Contributing

Start with the [contributor guide](CONTRIBUTING.md). For a development build on a Mac with full Xcode, CMake 3.15 or later and Node.js 20 or later, run these commands from the repository root.

```sh
./script/codex_setup.sh
./script/build_and_run.sh --build-only
```

[Development setup](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Release process](docs/MAC_RELEASES.md)

The [iPhone and iPad companion](iOS/README.md) is in development for iOS 26 and iPadOS 26 or later. For pairing tests, use a Debug build of the Mac app. The [desktop bridge](Companion/README.md) is a separate development tool.

## License

Keira’s native source, including the Swift renderer, is available under the [MIT license](LICENSE). See [licensing and attribution](LICENSING.md) for the other notices and the rights to Workshop content.

Keira is independent of Valve, Steam and Wallpaper Engine.
