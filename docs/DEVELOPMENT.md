# Developing Keira

[Contributing](../CONTRIBUTING.md) · [Architecture](ARCHITECTURE.md) · [Mac distribution](MAC_RELEASES.md)

## Build and run

Use macOS 26 or later, Swift 6 and a full Xcode installation. The build script selects `Xcode.app` or `Xcode-beta.app` automatically when the active developer directory only contains Command Line Tools.

```sh
./script/build_and_run.sh
```

The script builds the SwiftPM host and in-tree Scene renderer into
`Keira.app`, and builds the private wallpaper extension into a separately
signed stable `KeiraWallpaperProvider.app`. Keeping the provider container
independent lets ordinary Keira updates preserve WallpaperAgent's live process.
Build-only validation stays under `dist/` and never replaces an installed
bundle. Renderer builds are incremental after the first compile.
Useful variants:

```sh
./script/build_and_run.sh --verify
./script/build_and_run.sh --logs
./script/build_and_run.sh --debug
./script/build_and_run.sh --build-only --configuration release
```

Local builds automatically use the first available Apple Development identity;
if none is installed they fall back to an ad-hoc signature. Development signing
includes `get-task-allow`, which ExtensionKit requires before WallpaperAgent
will query this local provider. Distribution builds accept an explicit
Developer ID identity and enable the hardened runtime in Release:

```sh
KEIRA_SIGNING_IDENTITY="Developer ID Application: Example Corp (TEAMID)" \
  ./script/build_and_run.sh --build-only --configuration release
```

The screen saver and native wallpaper extension are signed first, the stable
provider host is sealed around the extension, and the main app is then signed.
Both apps are verified with `codesign --deep --strict`.
The [Mac distribution workflow](MAC_RELEASES.md) prepares notarized ZIP archives and a signed Sparkle feed when release credentials are available. See [Identity and distribution](IDENTITY.md)
for the canonical bundle identifiers and signing requirements.

Run tests with:

```sh
swift test
```

The iPhone and iPad companion is in development. Test [pairing](COMPANION_PAIRING.md)
with the default Debug build on a trusted network. Release builds exclude the
listener and pairing settings regardless of saved preferences. To check the
release configuration, build the Release bundle above and run
`swift test -c release --filter 'UserSettingsTests|testSettingsSearchFindsOneDestinationForCommonTasks'`.

Build the iOS companion and its test bundle with Xcode 27:

```sh
./script/build_ios.sh
```

## Codex and agent development

The checked-in Codex local environment under `.codex/` prepares new worktrees
and exposes Setup, Run, **Build & Update Keira (Default)**, Stage Build Only,
fast Check, Full Check, and component test actions in the desktop app. Its setup
validates the macOS/Xcode, Swift 6 and Node.js 20 toolchains,
resolves SwiftPM state, preflights the Scene renderer, and warms the Swift build
cache:

```sh
./script/codex_setup.sh
```

The normal agent handoff check exercises the Swift app, renderer source
contract, and dependency-free desktop companion without launching Keira:

```sh
./script/codex_check.sh
```

For native app or bundled-runtime changes, the default agent handoff refreshes
Keira automatically when it is already running; you do not need to ask on each
task. To invoke the same workflow manually, use the **Build & Update Keira
(Default)** Codex action or run:

```sh
./script/update_live.sh
```

By default the live updater pairs the development app with the Release Scene
renderer so interactive switching uses optimized texture and shader code.
Use `./script/update_live.sh --configuration debug` for a Debug renderer, or
`./script/update_live.sh --release` for a Release build of both components.

Each live update reserves a private directory under `dist/` for both bundles
and holds a per-user installation lock. Separate build-only checks retain
their own output paths. The updater checks the staged signatures before
changing the provider and rechecks the host before shutdown and installation.
If validation fails, the updater prints the stage path and leaves it for review.

The existing app continues running during the staged build. Once that bundle
passes packaging and signing validation, Keira quits normally, the new build is
installed and launched at `/Applications/Keira.app`, and the prior bundle is
retained as `dist/Keira-previous.zip` for rollback. The updater checks that
the installed host stays running for three seconds before reporting success.
The updater installs the wallpaper provider in
`~/Library/Application Support/Keira/KeiraWallpaperProvider.app`. To migrate a
running provider from `/Applications`, run `./script/update_live.sh --restart-provider`
once. Subsequent updates compare the provider by unsigned-payload fingerprint. An unchanged provider
container and PluginKit record are left completely untouched, and the updater
verifies that its exact PID survives the host relaunch. Changed provider code is
retained as a signed pending update while the current provider is active.
Rerun the updater when the provider is dormant. For an explicitly requested
provider restart, use `./script/update_live.sh --restart-provider`. After
validating the new bundles it requests termination of the current user's
verified extension only when the provider changed or needs to move. The wallpaper can briefly
pause. The updater refuses to replace an active or immediately relaunched
provider and never sends a termination signal to WallpaperAgent or the Metal
renderer.

The automatic refresh runs only after relevant checks pass. Documentation-only,
test-only, and Windows-companion-only changes do not relaunch Keira, and an app
that was not already running is not launched solely for handoff. **Stage Build
Only** remains available when a validated bundle is wanted without a relaunch.

For cross-component, renderer, packaging, screen saver, extension, or signing
changes, use `./script/codex_check.sh --full`. Repository-specific architecture,
safety, and validation guidance for coding agents lives in [AGENTS.md](../AGENTS.md). Use a
local macOS environment for native application work; generic Linux cloud
environments cannot validate Keira's Apple frameworks or signing pipeline.
