# Keira Steam Companion

This is a dependency-free Node.js 20+ prototype that makes the official
Wallpaper Engine Steam Workshop files already downloaded by desktop Steam on a
Windows PC or Mac available to a Keira client on the local network. It also
provides a small, persistent handoff queue for Workshop IDs requested by a
paired client such as Keira for iOS.

It does **not** sign in to Steam, imitate Wallpaper Engine's App ID, scrape the
Workshop, or bypass Workshop access controls. Steam and the installed Windows
copy of Wallpaper Engine remain responsible for subscribing and downloading,
consistent with Steamworks' documented [subscription and installation
flow](https://partner.steamgames.com/doc/features/workshop/implementation#ItemInstallation).
Consequently, subscriptions made on the same Steam account continue to download
normally wherever Steam and Wallpaper Engine support them; this companion only
mirrors the resulting completed library and reports whether a queued ID has
appeared in it.

## macOS users do not run this service

Keira for macOS implements this protocol natively. Open **Keira Settings →
iPhone & iPad**, leave nearby pairing enabled, and scan the QR code. The app
owns the listener, Bonjour advertisement, Keychain token, request queue, and
shutdown lifecycle; Node.js and a separately launched server are not required.
See the exact [QR and Bonjour contract](../docs/COMPANION_PAIRING.md).

This Node implementation remains the Windows bridge and a portable protocol
development fixture.

## Run the portable bridge on Windows

Install [Node.js 20 or newer](https://nodejs.org/), open PowerShell, then:

```powershell
cd C:\path\to\keira\Companion
npm test
node .\src\cli.js scan
node .\src\cli.js serve --host 0.0.0.0
```

On Windows, Steam is detected in the usual `Program Files (x86)\Steam` and
`Program Files\Steam` locations. For a custom installation:

```powershell
node .\src\cli.js serve --steam-root "D:\Apps\Steam" --host 0.0.0.0
```

The Windows service prints its port (43196 by default) and a generated pairing
token.
The token is persisted under `%LOCALAPPDATA%\Keira Companion\pairing-token`
so pairing survives restarts. On an upgrade, the bridge renames the original
directory in place. If the move fails, it keeps using the existing files. If
both directories exist separately, it uses the new one and leaves the original
untouched. A different location can be
selected with `--token-file`. Workshop requests are stored beside it in
`requests.json` by default; use `--request-file` to select another location.
The installed command is `keira-companion`.
Persisted pairing tokens must be 20–256 visible ASCII characters in a regular,
non-linked file; reads are capped before allocation and owner-only permissions
are required on POSIX hosts.

The default host is `127.0.0.1`, which is intentionally unreachable from another
device.
Use a specific private-LAN address when practical, or `--host 0.0.0.0` to listen
on all interfaces. Permit TCP port 43196 only on the Windows **Private** firewall
profile. This prototype uses token-authenticated plain HTTP, so do not expose it
to public Wi-Fi or the internet.

The service rescans Steam metadata whenever a client requests the manifest.
New and updated Workshop subscriptions therefore appear after Steam finishes
downloading them; no separate companion-side subscription action is needed.
Keira clients accept the printed address and token in their Pair Host workflow,
stage each snapshot, verify Steam did not change it mid-copy, and atomically
install it in a local library. The iOS companion can additionally submit one
Workshop ID to the request handoff before polling for Steam's completed result.

## Protocol v1

Every endpoint, including health, requires this header:

```http
Authorization: Bearer <pairing-token>
```

There are no cookies, HTML pages, redirects, or query-string credentials. The
small JSON/HTTP surface is directly usable from Swift `URLSession`:

| Method | Path | Result |
| --- | --- | --- |
| `GET` / `HEAD` | `/v1/health` | Protocol version and service health |
| `GET` / `HEAD` | `/v1/manifest` | Installed item metadata and complete file lists |
| `GET` / `HEAD` | `/v1/requests` | Queued Workshop IDs and current catalog availability |
| `POST` | `/v1/requests` | Queue one Workshop ID for a Steam subscription handoff |
| `GET` / `HEAD` | `/v1/items/{itemID}/files/{relative/path}` | One file |

Example manifest (absolute Windows paths are never exposed):

```json
{
  "protocolVersion": 1,
  "appId": "431960",
  "generatedAt": "2026-07-14T12:00:00.000Z",
  "items": [
    {
      "id": "1234567890",
      "title": "Example",
      "description": "A short public description.",
      "type": "scene",
      "contentRating": "everyone",
      "entrypoint": "scene.pkg",
      "manifestId": "18446744073709551615",
      "timeUpdated": "1710000000",
      "fileCount": 3,
      "sizeBytes": 1048576,
      "files": [
        {
          "path": "project.json",
          "sizeBytes": 512,
          "modifiedAtMs": 1710000000000,
          "sha256": "92f0626a60f0f788b53bb72f30ef1a4ad25025b78d44e92edc0a87e22ba7eaf5",
          "downloadPath": "/v1/items/1234567890/files/project.json"
        }
      ]
    }
  ],
  "warnings": []
}
```

Workshop item IDs and manifest IDs remain strings because Steam's 64-bit IDs
are not exactly representable by JSON/JavaScript numbers. File paths always use
`/` separators and each manifest entry includes its already percent-encoded
download path. Each file also includes a lowercase hexadecimal SHA-256 digest
computed while holding the exact regular-file snapshot open; clients can reject
a transfer if its bytes no longer match that snapshot. Unchanged digests are
reused from a bounded cache keyed by device, inode, size, modification time, and
change time, so refreshing a stable catalog does not reread every file. The
public `contentRating` is normalized from `project.json`'s `contentrating`; a
missing, invalid, or overlong value fails closed to `mature`.
Public titles and descriptions are NFC-normalized with whitespace collapsed and
are truncated on Unicode-scalar boundaries to 512 bytes and 4 KiB respectively.

Encoded manifest responses are capped at 15 MiB, safely below the iOS client's
16 MiB input ceiling. If all installed items or catalog warnings cannot fit, the
companion omits the excess entries and includes a `MANIFEST_ITEMS_OMITTED` or
`MANIFEST_WARNINGS_OMITTED` warning. An omitted item is not available through
the file endpoint until a later refresh can advertise its complete snapshot.
Catalog scans retain at most 10,000 warnings and use `SCAN_WARNINGS_OMITTED` as
the final entry when additional warnings were suppressed.
Downloads support
`HEAD`, one standard `Range: bytes=...`
request, `ETag`, and `If-None-Match`, which permits resumable and incremental
clients without loading large videos into memory. The current Mac client skips
items whose complete snapshot is unchanged, but it fully downloads each changed
item; partial-file resume and conditional requests are not implemented yet.

## Workshop request handoff

This Node request endpoint deliberately records an ID; it does not download or
subscribe to anything. The native macOS host persists the same handoff first,
then may best-effort ask Steam to subscribe when the Mac user has already saved
an API key and public details confirm app ID `431960`; Steam failure never loses
the queued request. Submit exactly one decimal-string `itemId`:

```http
POST /v1/requests
Authorization: Bearer <pairing-token>
Content-Type: application/json

{"itemId":"1234567890"}
```

The response includes the canonical Steam Workshop page and whether the item is
already in the companion's current completed catalog:

```json
{
  "protocolVersion": 1,
  "appId": "431960",
  "created": true,
  "request": {
    "itemId": "1234567890",
    "available": false,
    "workshopURL": "https://steamcommunity.com/sharedfiles/filedetails/?id=1234567890"
  }
}
```

Open that URL and subscribe using Steam. A separately authenticated iOS flow
may instead attempt Steam's undocumented Web API subscription action; any Steam login,
session, or API credential stays between that client and Steam and must never be
sent to this companion. After the same Steam account downloads the item on a
compatible desktop installation, `GET /v1/requests` changes its `available`
value to `true` and `/v1/manifest` exposes its verified files.

The queue does not run SteamCMD, imitate Wallpaper Engine, accept Steam
credentials, bypass platform compatibility, or claim that a queued item is a
download. Steam remains authoritative. In particular, detecting a macOS Steam
root does not guarantee that Steam will install Windows-only Wallpaper Engine
Workshop content there; such a request remains unavailable until it appears in
a completed official Steam catalog that the companion can scan.

Request submissions are intentionally narrow: JSON bodies are limited to 1
KiB, IDs must be non-zero unsigned 64-bit decimal strings, extra fields and
query strings are rejected, and compressed request bodies are not accepted.
The server accepts at most 30 authenticated submissions per minute and stores at
most 256 unique IDs. When a new request needs space, entries that are already in
Steam's completed catalog are pruned first; the server returns `queue_full` only
when all 256 retained entries are still pending. The queue file is bounded to 64
KiB, rejects linked or non-regular targets and overlong paths, is replaced
atomically, and is forced to owner-only `0600` permissions on platforms that
implement POSIX modes. Companion processes sharing a request file coordinate
updates through an owner-only lock so one process cannot overwrite another's
new ID.

## Filesystem boundary

The companion reads `steamapps/libraryfolders.vdf`, then each library's
`steamapps/workshop/appworkshop_431960.acf`. It advertises only numeric item IDs
present in both Steam's installed-item and item-detail tables, only while
`NeedsUpdate` and `NeedsDownload` are both zero, only when the installed
manifest matches the latest detail manifest, and only when the corresponding
`workshop/content/431960/{id}` directory exists.

Steam metadata is also untrusted input. `libraryfolders.vdf` is limited to 4
MiB and each `appworkshop_431960.acf` to 16 MiB; both are opened without
following their final path and are read from a stable regular-file handle.
KeyValues parsing is capped at 16 MiB of source, 64 nested objects, and 250,000
total entries. `project.json` metadata is limited to 4 MiB and is accepted only
from the exact device/inode/size/timestamp snapshot that was hashed during item
enumeration.

Only files in the latest generated manifest are downloadable. All download
paths are decoded segment-by-segment. Empty segments, `.`, `..`,
encoded slashes, backslashes, NUL bytes, symbolic links/junctions, non-regular
files, and any resolved path outside the item root are rejected. The checks run
both during scanning and again immediately before every download. The final
file is opened with no-follow semantics where the host supports them, its open
handle is matched to the validated device/inode/size/timestamp snapshot, and
the response streams that handle rather than reopening its pathname. To keep a
snapshot portable to iOS, an entire item is also rejected if it contains a
colon, the reserved root `.keira-ios-sync.json` marker, an overlong segment or
path, a case-insensitive NFC path collision, more than 200,000 total directory
entries, more than 64 nested directories, more than 100,000 files, a file larger
than 8 GiB, or more than 12 GiB in total. Portable raw and encoded path limits
are checked before descending into any directory.

## Prototype limits

- There is no packaged Windows installer or background-service registration yet.
- Steam must be running normally to download subscription changes.
- Queuing an ID is only a handoff; it does not cause Steam to subscribe or download.
- HTTP is suitable only for a trusted private LAN; production pairing should
  add an authenticated encrypted transport.
- This transports Wallpaper Engine project files. Rendering compatibility is a
  separate concern, especially for proprietary `scene.pkg` scene behavior.
