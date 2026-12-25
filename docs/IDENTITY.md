# Keira identity and distribution

Use **Keira** in app names, interface text, and web copy. The original
expansion, *Keira Engine for Interactive Rendering & Animation*, explains
the name. The Mac app and its executable are both named `Keira`. The packaged
provider and extension use `KeiraWallpaperProvider` and `KeiraWallpaperExtension`.
Use `Keira` for the Swift module and shared icon, `KeiraSceneRenderer` for
the bundled helper and `Keira` in type names, functions and license notices.
Keep signed identifiers stable. The installer
normalizes Library folder casing on case-insensitive volumes. Existing data on
case-sensitive volumes stays in its original directory. The primary domain is
[keiraengine.com](https://keiraengine.com). The app opens stable links on
[app.keiraengine.com](https://app.keiraengine.com/) for [updates](https://app.keiraengine.com/updates),
[help](https://app.keiraengine.com/help), [support](https://app.keiraengine.com/support)
and [privacy](https://app.keiraengine.com/privacy). Keep these paths working for
older installations when the website changes.

The [app link Worker](../script/app-links/links.mjs) only accepts known paths.
It checks the production website for the support and privacy pages and the
installation section of the Mac guide. Until those are available it serves
short local pages. It has no access to private releases, the preview or any
paired device. The website controls when a download appears.

Test changes with `node --test script/Tests/app-links.test.mjs`. To preview the
bundle use `npx wrangler deploy --dry-run --config script/app-links/wrangler.json`.
For an authorized rollout use the same command without `--dry-run`, then check
each link above. This Worker has its own custom domain and deploys independently
of the website.

## Canonical identities

- Main application: `com.keiraengine.keira`
- iOS companion application: `com.keiraengine.keira.ios`
- iOS deep-link scheme: `keira`
- Companion Bonjour service type (Debug builds on Mac): `_keira._tcp`
- Native host Keychain service/account:
  `com.keiraengine.keira.companion` / `host-pairing-token`
- SwiftPM resource bundle: `com.keiraengine.keira.resources`
- Native wallpaper extension: `com.keiraengine.keira.wallpaper-extension`
- Stable wallpaper provider host: `com.keiraengine.keira.wallpaper-provider`
- Screen saver: `com.keiraengine.keira.screensaver`
- Scene renderer: `com.keiraengine.keira.scene-renderer`
- Windows companion Keychain service: `com.keiraengine.keira.companion`
- Scene provider marker: `KeiraSceneProviderProtocolVersion`
- Scene provider environment namespace: `KEIRA_SCENE_*`
- Companion package and command: `keira-windows-companion` and
  `keira-companion`

Keira owns these user-visible locations:

- `~/Library/Application Support/Keira`
- `~/Library/Caches/Keira`
- `~/Library/Logs/Keira`
- `~/Library/Screen Savers/Keira.saver`
- `%LOCALAPPDATA%\Keira Companion` on Windows
- `Application Support/Keira` inside the iOS application container

The live updater normalizes the case of existing Library directories,
the shader cache and the installed screen saver on case-insensitive volumes.
It preserves distinct paths on case-sensitive volumes. New bundles use
`KeiraAbsoluteSceneFraming` and the title-case provider marker. The host
can read the earlier spellings from existing providers. Keep the lowercase
reverse-DNS identifiers, environment variables and compiler flags stable.
Recreate any Shortcuts made with prerelease iOS action identifiers.

The application does not ship aliases for another product identity. Changing
any identifier above is a coordinated signing and data-boundary change and must
update the host, nested bundles, notification names, protocol tests, packaging
checks, and documentation together.

## Signing and release requirements

Local builds use the first available Apple Development identity and fall back
to an ad-hoc signature only when none is installed. Development-signed host and
extension bundles include `com.apple.security.get-task-allow`; without the
Xcode-equivalent development entitlement, WallpaperAgent registers the local
extension but does not request its Settings catalog. Release builds enable
hardened runtime and accept `KEIRA_SIGNING_IDENTITY`. The build signs nested
code first and verifies the finished app with `codesign --deep --strict`.

The canonical visible application is `/Applications/Keira.app`. The private
extension has an independent, stable containing app at
`~/Library/Application Support/Keira/KeiraWallpaperProvider.app/Contents/Extensions/KeiraWallpaperExtension.appex`.
Both are signed by the same team and verified independently. This split is a
lifecycle boundary: replacing or relaunching Keira never changes the signed
container that WallpaperAgent is actively serving.

Build-only artifacts remain under `dist/`. On launch, Keira requires PluginKit
to report exactly one provider at the stable provider-host path. A healthy
record is queried without mutation. Host-only updates fingerprint and discard
the redundant staged provider, then verify that the exact provider PID survives
the Keira quit/install/relaunch cycle. If provider code changed while it is
active, the signed provider update remains pending until the process exits
naturally, unless an explicit `--restart-provider` requests termination of
the verified extension. When dormant, the updater replaces and registers the provider before
arming bounded receipt recovery. An already-installed
`~/Library/Screen Savers/Keira.saver` is refreshed only when its bytes changed.

The [Mac distribution workflow](MAC_RELEASES.md) uses a notarized ZIP and an optional signed Sparkle feed. The experimental provider remains a separate development install. There is no app group, login-item helper or LaunchAgent. Launch at login
uses `SMAppService.mainApp` from the main app. New distribution surfaces must
use the Keira identities above.

The iOS target uses automatic Apple signing from Xcode and has no Wallpaper or
PosterBoard entitlement. Local-network and add-only Photo Library access are
explained at runtime. Pairing and Steam API tokens use the device-only,
non-synchronizing Keychain. Adding a future iOS extension or app group is a
coordinated identity/data-boundary change and is not implied by the current
App Intents integration.
