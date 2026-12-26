# Contributing to Keira

If a wallpaper renders incorrectly, the [wallpaper report](https://github.com/declanhuggins/keira/issues/new?template=wallpaper.yml) is the best place to start. Include the Workshop ID and the smallest visible difference. Search [existing issues](https://github.com/declanhuggins/keira/issues) first. Please follow the [security policy](SECURITY.md) for confidential reports.

## Working on a change

1. For a new feature or a change to the renderer protocol, describe the intended behavior in an issue first. Small fixes can go straight to a pull request.
2. Start from an up-to-date `main` on a short-lived branch such as `fix/display-restore`, `feat/collection-order` or `docs/steam-setup`. Use a fork if you don't have write access.
3. Keep commits focused. Use a short imperative subject that describes the result, for example `Restore display assignments after reconnecting a dock`. Explain non-obvious tradeoffs in the body.
4. Include a regression test for a bug. For a visual fix, give the before and after behavior, hardware and OS version. Only share media you can redistribute.
5. Open a draft pull request against `main`. Link the issue and record the checks you ran. Mark it ready when the change is complete. Resolve review conversations and bring your branch up to date with `main`. GitHub requires both checks and uses the PR title for the squash commit. The topic branch is removed after merging.

Follow the [community code of conduct](docs/CODE_OF_CONDUCT.md) in reports and reviews. Describe what you observed and share enough context to reproduce it.

## Development setup

The Mac app needs macOS 26 or later, full Xcode and CMake 3.15 or later. The first bundle build downloads and verifies the pinned Now Playing adapter. Use Xcode 27 with the iOS 27 SDK for the full suite, and Node.js 20 or later for the desktop bridge. Run `./script/codex_setup.sh` once. The [development guide](docs/DEVELOPMENT.md) covers builds and live debugging.

| Change | How to check it |
| --- | --- |
| Mac app | `swift test` |
| Scene renderer | `KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug` |
| Desktop bridge | `npm test --prefix Companion` |
| iOS companion | `swift test --package-path iOS` and `./script/build_ios.sh` |
| Packaging, renderer or multiple components | `KEIRA_RENDERER=mit ./script/codex_check.sh --full` and `./script/Tests/ReleaseTests.sh` |

Use synthetic fixtures in temporary folders. Keep tests independent of your Steam library, account, real desktop and paired devices. Never commit downloaded wallpapers, shared assets, signing material or private captures. Keep the external compatibility provider outside this repository. Review [licensing](LICENSING.md) before introducing code or dependencies.

## Maintaining the project

Triage reproducible issues by area. For wallpaper reports, search for the Workshop ID, note the first affected build and link duplicates to the original report. Include the eventual fix in the release notes. The [release guide](docs/MAC_RELEASES.md) describes the checks for a signed Mac download.
