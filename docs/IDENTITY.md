# Keira identity and distribution

Use **Keira** in app names, interface text, and web copy. The original
expansion, *Keira Engine for Interactive Rendering & Animation*, explains
the name. The Mac app and its executable are both named `Keira`. The packaged
provider and extension use `KeiraWallpaperProvider` and `KeiraWallpaperExtension`.
Use `Keira` for the Swift module and shared icon, `KeiraSceneRenderer` for
the bundled helper and `Keira` in type names, functions and license notices.
Keep signed identifiers stable. The primary domain is
[keiraengine.com](https://keiraengine.com). The app opens stable links on
[app.keiraengine.com](https://app.keiraengine.com/) for [updates](https://app.keiraengine.com/updates),
[help](https://app.keiraengine.com/help), [support](https://app.keiraengine.com/support)
and [privacy](https://app.keiraengine.com/privacy). Keep these paths working for
older installations when the website changes.

The [app link Worker](../script/app-links/links.mjs) only accepts known paths.
It checks the production website for the support and privacy pages and the
installation section of the guide. If a page is unavailable, the Worker serves a short fallback page.

Test changes with `node --test script/Tests/app-links.test.mjs`. To preview the
bundle use `npx wrangler deploy --dry-run --config script/app-links/wrangler.json`.
After deployment, check each link above. This Worker has its own custom domain and deploys independently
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

On case-sensitive volumes, Keira checks for an existing Library directory under the older capitalization before creating a new one. Keep reverse-DNS identifiers, environment variables and compiler flags stable.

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

Build-only artifacts remain under `dist/`. The [Mac distribution workflow](MAC_RELEASES.md) packages the separately notarized provider inside Keira. Keira verifies the archive and the signing identities before installing the provider. Updates wait for an active provider to exit.

There is no app group, login-item helper or LaunchAgent. Launch at login
uses `SMAppService.mainApp` from the main app. New distribution surfaces must
use the Keira identities above.

The iOS target uses automatic Apple signing from Xcode and has no Wallpaper or
PosterBoard entitlement. Local-network and add-only Photo Library access are
explained at runtime. Pairing and Steam API tokens use the device-only,
non-synchronizing Keychain. Adding a future iOS extension or app group is a
coordinated identity/data-boundary change and is not implied by the current
App Intents integration.
