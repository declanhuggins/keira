# Keira agent guide

## What this repository is

Keira is a native macOS 26+ animated-wallpaper host with an iOS 26+ companion.
The primary application is Swift 6/AppKit/SwiftUI, with an isolated Swift
and Metal scene renderer and a dependency-free Node.js desktop bridge.

The main wallpaper host remains macOS-only; `iOS/` is a native companion target.
Use a full Xcode installation when available; the build scripts select Xcode or
Xcode Beta when `xcode-select` points at Command Line Tools.

Prefer a Codex local environment on macOS for application work. A generic Linux
cloud environment cannot validate AppKit, UIKit, Metal, code signing, the screen
saver, or private wallpaper experiments; cloud work is suitable only for
isolated portable areas such as `Companion/` or documentation.

## Repository map

- `Sources/Keira/`: MIT-licensed Swift application and bundled resources.
- `Tests/KeiraTests/`: SwiftPM unit and integration tests.
- `KeiraRenderer/`: separately executable MIT Swift, Core Image and Metal renderer.
- `Companion/`: dependency-free Node.js 20+ Windows/macOS desktop bridge and tests.
- `iOS/`: native iOS 26+ companion application, portable core package, and tests.
- `ScreenSaver/`: public macOS screen saver module.
- `NativeWallpaperExtension/`: experimental macOS 26+ private-API extension.
- `script/`: canonical build, packaging, diagnostics, and agent helper scripts.
- `docs/`: architecture, compatibility, safety, and renderer documentation.

Read the nearest component README and the relevant document in `docs/` before
changing a subsystem boundary. In particular, consult `docs/ARCHITECTURE.md`,
`docs/COMPATIBILITY.md`, and `docs/SCENE_RUNTIME.md` for renderer work.

## Setup and routine verification

The checked-in Codex local environment runs this once for a new worktree:

```sh
./script/codex_setup.sh
```

Use the fast project check for most changes:

```sh
./script/codex_check.sh
```

Useful targeted commands:

```sh
swift test
swift test --filter TestType/testMethod
npm test --prefix Companion
swift test --package-path iOS
./script/build_ios.sh
./script/build_scene_renderer.sh prepare
./script/build_scene_renderer.sh test --configuration Debug
./script/build_and_run.sh --build-only
```

Run `./script/codex_check.sh --full` when a change crosses components or affects
the renderer, packaging, screen saver, native extension, signing, or release
assembly. The full check builds the signed application bundle but never launches
it. Use `./script/build_and_run.sh` only when interactive app testing is needed.

## Default live handoff

After completing and validating a change that affects the native Keira app or
one of its bundled runtime components, check whether `Keira` is
already running. If it is, the default final handoff step is:

```sh
./script/update_live.sh
```

It builds and validates beside the live app, requests a normal quit, retains one
rollback bundle, installs the update, and relaunches Keira. The user's standing
preference authorizes this safe live refresh; do not wait for another explicit
request and do not stop after merely staging the bundle.

Only refresh after the relevant checks pass and the change is ready for the user
to try. Do not refresh for documentation-only, test-only, `Companion/`-only, or
otherwise non-native changes. If Keira is not already running, do not launch it
solely for handoff unless the user asks. If the updater cannot stop the graphics
stack safely or the new app fails to launch, report that result and preserve its
staged or rollback bundles.

## Validation by change area

- Swift application or tests: run `swift test`.
- `Companion/`: run `npm test --prefix Companion`.
- `iOS/Sources/Core` changes: run `swift test --package-path iOS`.
- iOS application, resources, App Intents, or export changes: run
  `./script/build_ios.sh`; simulator launch/testing additionally requires an
  installed iOS runtime.
- `KeiraRenderer/`: run `KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug`.
- Packaging, resources, screen saver, entitlements, or build scripts: run the
  build-only command; prefer the full check before handoff.
- `NativeWallpaperExtension/`: also run its build on macOS 26+ with full Xcode.
- Documentation-only changes: verify paths, commands, links, and compatibility
  claims against the source; a build is normally unnecessary.

Report any check that could not run and the environmental reason. Do not replace
a failed macOS validation with a Linux-only approximation.

## Architectural and safety invariants

- Keep the external GPL compatibility implementation outside this repository.
  Keep its notices with that source. Do not copy or link it into the MIT host
  or the in-tree helper. Preserve both MIT notices and update `LICENSING.md`
  when provenance changes. A local `keira.compatibilityRoot` Git setting may
  select that external build for testing. Respect the selected live provider.
- Treat every wallpaper, manifest, archive, shader, URL, and companion response
  as untrusted input. Preserve size/count bounds, path containment, symlink
  rejection, network restrictions, and application-wallpaper blocking.
- Keep scene playback, SceneScript, and audio response opt-in. Do not silently
  widen sandbox, entitlement, JIT, private-framework, or network privileges.
- The Keira bundle, service, notification, and Scene Provider identifiers are
  coordinated identity surfaces. Do not rename or remove them without reading
  `docs/IDENTITY.md` and updating identity and packaging tests.
- Do not directly kill or replace a running Keira or scene renderer
  process. Existing build scripts stage build-only output when a live process is
  found; live handoff must use `script/update_live.sh`, which requests a normal
  shutdown and refuses to force-kill the Metal process.
- Preserve Swift 6 concurrency correctness and keep UI state on the appropriate
  actor. Prefer existing dependency-injection seams and deterministic tests over
  global state, sleeps, or live Steam/network dependencies.
- Keep tests hermetic: use temporary directories and fixtures, and do not read or
  modify the user's real Steam library, wallpaper store, or application data.

## GitHub collaboration

Treat work in this private repository as public-facing. Start each independent
native task on a short-lived, descriptive branch from updated `main`. Use
`fix/`, `feat/`, `docs/` or `chore/` with a meaningful topic. Keep working
on the existing branch for follow-ups. Preserve other contributors’ changes.
Commit the scoped, validated work with a concise imperative subject. Never
stage the whole shared working directory. Follow [CONTRIBUTING.md](CONTRIBUTING.md).

When GitHub delivery is requested, push the topic branch and open a draft
pull request against `main` with verification evidence. Keep merge, release
publication and visibility changes under maintainer control. Preserve signing,
branch protections and review history. Never copy Workshop recordings or the
separate product site into the native Git history.

For website changes, use the separate [keiraengine-com](https://github.com/declanhuggins/keiraengine-com)
checkout. Older checkouts of this native repository may still contain ignored
Next.js files. Keep site changes in the website repository and follow the
[Cloudflare release handoff](docs/MAC_RELEASES.md#website-handoff).

## Change discipline

Make focused changes and add regression coverage for behavioral fixes. Keep
generated output out of source control (`.build/`, `dist/`, `DerivedData/`, and
component build directories are ignored). Update the relevant README or `docs/`
page when commands, compatibility, protocol behavior, security policy, or
architecture changes.

<!-- BEGIN:nextjs-agent-rules -->

# This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->
