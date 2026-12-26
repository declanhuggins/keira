<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/keira-dark.svg">
    <img alt="Keira" src="docs/brand/keira-light.svg" width="196">
  </picture>
</p>

<h1 align="center">Your Wallpaper Engine library on Mac</h1>

<p align="center">
  <a href="https://keiraengine.com/download/"><strong>Download for Mac</strong></a> ·
  <a href="https://keiraengine.com/#browse">Compare with Wallpaper Engine</a> ·
  <a href="docs/MAC_GUIDE.md">User guide</a>
</p>

Keira is a free, open-source app for Apple silicon Macs. Browse Steam Workshop and play supported live wallpapers directly on your desktop.

Keira’s [Metal renderer](KeiraRenderer/) animates each layer in real time. Depending on the wallpaper, you can move the camera with your pointer, change the lighting or let the animation respond to music.

You can also [make your own wallpaper](docs/WALLPAPER_EDITOR.md), import a video or use the wallpapers built into macOS. Each display can have its own wallpaper or collection.

## Get Keira

Keira requires **macOS 26 or later**. Open the downloaded ZIP and drag **Keira.app** to **Applications**.

You can browse as a guest. To download wallpapers from Steam Workshop, sign in with a Steam account that owns Wallpaper Engine. If you already have a project, choose **File → Import Wallpapers…**.

For wallpapers marked **Scene**, [set up playback](docs/MAC_GUIDE.md#your-first-workshop-wallpaper) to install the shared assets and enable the renderer. Support for this format is experimental. Some projects look different or won’t run. See [compatibility](docs/COMPATIBILITY.md) for details.

## Build from source

Install Xcode, Python 3 and CMake 3.15 or later. From the repository root, run

```sh
./script/build_and_run.sh --build-only
```

The script builds `dist/Keira.app` without installing or launching it. If Keira or its renderer is running, look for `dist/Keira-staged.app` instead.

[Build options and tests](docs/DEVELOPMENT.md) · [Contributing](CONTRIBUTING.md)

## Support

If a wallpaper looks wrong, [report it](https://github.com/declanhuggins/keira/issues/new?template=wallpaper.yml) with its Workshop link and a description of what you expected to see. For other problems, [search issues](https://github.com/declanhuggins/keira/issues) or [open a bug report](https://github.com/declanhuggins/keira/issues/new?template=bug.yml). Please [report security issues privately](SECURITY.md).

## License

Keira and its renderer use the [MIT license](LICENSE). [Third-party software and wallpapers](LICENSING.md) have their own licenses. Keira is independent of Valve and Wallpaper Engine.
