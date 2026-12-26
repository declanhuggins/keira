# Developing Keira

[Architecture](ARCHITECTURE.md) · [Contributing](../CONTRIBUTING.md) · [Mac distribution](MAC_RELEASES.md)

## Build the Mac app

On an Apple silicon Mac running macOS 26 or later, install full Xcode with the macOS SDK, Swift 6 and CMake 3.15 or later. Run this from the root of the source tree.

```sh
./script/build_and_run.sh --build-only
```

The first build downloads and verifies pinned copies of FreeType and the Now Playing adapter. It packages Keira, its scene renderer and screen saver in `dist/Keira.app`. If Keira or its renderer is running, the new copy is named `Keira-staged.app`. The experimental wallpaper provider has a separate bundle. Neither app is installed or launched by this command.

The script uses an Apple Development identity if available and falls back to an ad hoc signature. Set `KEIRA_SIGNING_IDENTITY=-` to explicitly request ad hoc signing. To build an optimized app, add `--configuration release`. A local Release build does not go through Apple notarization.

If Xcode can’t find an SDK, check `xcode-select -p`. To select Xcode for the current shell, run `export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`, adjusting the path to your installation.

## Run tests

Install Node.js 20 or later with npm for the desktop bridge and Python 3.11 or later for the test tools. Use Xcode 27 with the iOS 27 SDK for the full suite. The [contributor guide](../CONTRIBUTING.md#tests) lists individual test commands.

| Command | What it does |
| --- | --- |
| `./script/setup.sh` | Checks the toolchain, resolves Swift packages, builds the host and checks the bridge’s JavaScript syntax. |
| `./script/check.sh` | Checks the renderer source and runs the Mac app, desktop bridge and iOS core tests. |
| `./script/check.sh --full` | Also tests the wallpaper extension, renderer and export tools, then builds the Mac app, iOS app and test bundle. |
| `./script/Tests/ReleaseTests.sh` | Checks version numbering, release notes and the source archive. |

Use a physical Mac with Metal for the full renderer suite. Linux can run the desktop bridge and portable script tests. AppKit, UIKit and signing require the Apple toolchain.

## Install a development build

```sh
./script/update_live.sh
```

This **replaces your installed copy** in `/Applications`. The updater verifies the staged app, requests a normal quit, saves the old app to `dist/Keira-previous.zip` and starts the replacement. A failed validation leaves the staged build for inspection. Running `./script/build_and_run.sh` without arguments also installs and launches Keira.

The updater pairs a Debug app with an optimized renderer by default. Use `--configuration debug` for a Debug renderer or `--release` to optimize both. Test [companion pairing](COMPANION_PAIRING.md) on a trusted network with the Debug app. Release builds omit pairing and the listener.

The [experimental provider](../NativeWallpaperExtension/README.md) lives in `~/Library/Application Support/Keira/KeiraWallpaperProvider.app`. If it is active, the updater stages a changed provider for later. Run the updater again when the provider is idle. To request a provider restart or migrate an older installation, use `./script/update_live.sh --restart-provider`. The wallpaper may pause briefly.
