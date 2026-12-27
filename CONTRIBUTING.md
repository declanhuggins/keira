# Contributing to Keira

For a wallpaper that looks wrong, [search issues](https://github.com/declanhuggins/keira/issues) by Workshop ID. If nobody has reported it, [open a wallpaper report](https://github.com/declanhuggins/keira/issues/new?template=wallpaper.yml) and describe the difference you see. Please report [security issues privately](SECURITY.md).

## Pull requests

Use `dev` for ongoing work. Start topic branches from the latest `dev` and target `dev` when opening a pull request. Reserve pull requests to `main` for [new releases](docs/MAC_RELEASES.md).

If you’re proposing a feature or changing the renderer protocol, open an issue first so we can agree on the behavior.

Explain what changed, how to reproduce the original problem and which checks you ran. Add a regression test for a fix. For visual changes, include the Mac model, macOS version and before-and-after images if you can share them. Keep the branch up to date with its target while it’s under review.

## Tests

See [Developing Keira](docs/DEVELOPMENT.md) for the required tools and how to build without installing. Choose the checks that exercise your change.

| Component | Command |
| --- | --- |
| Mac app | `swift test` |
| Scene renderer | `./script/lib/build_scene_renderer.sh test --configuration Debug` |
| Desktop bridge | `npm test --prefix Companion` |
| iPhone and iPad app | `swift test --package-path iOS` and `./script/lib/build_ios.sh` |
| Packaging or changes across components | `./script/test.sh --full` and `./script/Tests/ReleaseTests.sh` |

Use synthetic fixtures in temporary directories. Tests should run without a personal Steam library, production credentials or paired devices. Keep downloaded wallpapers, shared assets, pairing codes and signing material out of commits and reports.

## Code and assets

Treat wallpaper archives, shaders, URLs and companion responses as untrusted. Preserve file size limits, path checks and network restrictions. New installs enable Scene playback, SceneScript and audio-responsive visuals. Honor saved choices and macOS permissions. Keep Now Playing metadata sharing opt-in.

Review [licensing](LICENSING.md) when adding dependencies or assets, and check [bundle identity](docs/IDENTITY.md) before changing identifiers.

Please follow the [code of conduct](docs/CODE_OF_CONDUCT.md) in issues and reviews.
