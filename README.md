<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/keira-dark.svg">
    <img alt="Keira" src="docs/brand/keira-light.svg" width="196">
  </picture>
</p>

<h1 align="center">Wallpaper Engine scenes on your Mac.</h1>

<p align="center">Keira is a free, open-source Mac app that plays supported scenes from Steam Workshop. Its native renderer runs on Apple silicon.</p>

<p align="center">
  <a href="#get-keira">Get Keira for Mac</a> ·
  <a href="docs/MAC_GUIDE.md">Mac guide</a> ·
  <a href="#support">Support</a>
</p>

## Play a Workshop scene

1. Turn on **Discover** in Settings → Steam Workshop. Browse scenes as a guest or paste a Workshop link.
2. Choose **Download** and sign in with a Steam account that owns Wallpaper Engine. Install the [shared scene assets](docs/STEAM_DOWNLOADS.md#shared-scene-assets) if prompted.
3. Enable scene playback in **Settings → Scene Wallpapers**. Select the scene in your Library and press **⌘Return** to apply it to your desktop.

Scene playback is experimental and off by default. SceneScript and audio response stay off until you enable them separately. [Compatibility varies](docs/COMPATIBILITY.md). Some scenes look different or fail to load. Keira blocks executable Application wallpapers.

The [interactive comparison](https://keiraengine.com/#browse) shows the same scene in Keira and Wallpaper Engine side by side.

## Get Keira

**Apple silicon · macOS 26 or later**

[Download the latest version for Mac](https://keiraengine.com/download/) when available. Until the first public release, the link opens the installation guide. You can [build from source](#build-from-source) in the meantime.

To install a release, open the signed and notarized ZIP in Finder, drag **Keira.app** into **Applications** and open it there.

## A schedule for each display

Keep a favorite scene on your MacBook. On your external display, [schedule a collection](docs/MAC_GUIDE.md#wallpapers-on-each-display) to change scenes every hour during the day and show one wallpaper all evening.

You can also use built-in macOS wallpapers, including Apple Aerials, or [import your own videos](docs/LOCAL_VIDEO.md) without Steam.

## Share a wallpaper

In the current [source build](#build-from-source), right-click a wallpaper in your Library and choose **Share…** to [send a copy](docs/WALLPAPER_SHARING.md) via AirDrop or Messages. Your friend can open the file in Keira to import it.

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

## Build from source

On a Mac with full Xcode, Swift 6, CMake 3.15 or later and Node.js 20 or later, run these commands from the repository root.

```sh
./script/codex_setup.sh
./script/build_and_run.sh --build-only
```

The build creates a development app in `dist/` without installing or launching it.

## Contributing

[Contributor guide](CONTRIBUTING.md) · [Development setup](docs/DEVELOPMENT.md) · [Architecture](docs/ARCHITECTURE.md) · [Release process](docs/MAC_RELEASES.md)

The [iPhone and iPad companion](iOS/README.md) is in development for iOS 26 and iPadOS 26 or later. For pairing tests, use a Debug build of the Mac app. The [desktop bridge](Companion/README.md) is a separate development tool.

## License

Keira’s native source, including the Swift renderer, is available under the [MIT license](LICENSE). See [licensing and attribution](LICENSING.md) for the other notices and the rights to Workshop content.

Keira is independent of Valve, Steam and Wallpaper Engine.
