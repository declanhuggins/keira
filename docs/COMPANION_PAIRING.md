# Keira companion pairing contract

The iPhone and iPad companion is in development. Only Debug builds of Keira
for Mac include the host. Release builds exclude the listener, Bonjour
advertisement and pairing screen, even if pairing was enabled in a previous build.

When **Settings → iPhone & iPad → Allow pairing on this network** is enabled
in a Debug build, Keira runs the service while the app is open, advertises it
through Bonjour and shows the pairing QR code. No separate server is required.

## Protocol-v1 QR payload

The exact payload is:

```text
keira://pair?v=1&url=<percent-encoded base URL>&token=<percent-encoded bearer token>&name=<optional percent-encoded display name>
```

Values use RFC 3986 percent encoding exactly once. In particular, `:` and `/`
inside the nested base URL are encoded. Receivers decode once using Foundation
`URLComponents.queryItems`, reject duplicate or unknown fields, require `v=1`,
and validate the authenticated `/v1/manifest` response as protocol version `1`
and Wallpaper Engine app ID `431960` before saving the host.

The bearer token is a 32-byte random value encoded as unpadded base64url. It is
long-lived and shared by paired devices until the Mac user rotates it. macOS
stores it in the device-only, non-synchronizing Keychain under service
`com.keiraengine.keira.companion`, account `host-pairing-token`. Rotation
restarts the listener, regenerates the QR payload, and disconnects previously
paired devices. The token must never enter logs, URLs outside the displayed QR
payload, Bonjour metadata, or Workshop files.

## Bonjour discovery

- Service type: `_keira._tcp`
- Instance name: the NFC Mac display name, truncated on Unicode-scalar
  boundaries to the DNS-SD limit of 63 UTF-8 bytes
- Advertised port: the listener's actual bound TCP port
- TXT keys: `v=1`, `appId=431960`, and optional `name=<display name>`
- Forbidden TXT key: `token`

Bonjour discovery is a convenience hint only. It may prefill the address and
name, but discovery alone never grants access; the QR or a separately entered
token is still required.

## Network and request behavior

Keira prefers its `.local` name or a private IPv4 address for the QR. Other
private addresses, including Tailscale's `100.64.0.0/10` range, remain available
for manual pairing. Protocol-v1 HTTP is appropriate only on a trusted private
LAN or an encrypted overlay such as Tailscale; the bearer token authenticates
requests but does not encrypt traffic.

Every endpoint requires `Authorization: Bearer <token>`. Catalog construction
streams descriptor-relative directory entries, rejects links and changed
snapshots, applies file/path/count/size bounds, coalesces concurrent scans, and
serves only the exact regular-file snapshots present in the bounded manifest.
The native host keeps a short-lived manifest snapshot and a bounded SHA-256
cache keyed by the file's device, inode, size, modification time, and change
time. Unchanged multi-gigabyte Workshop libraries therefore do not need to be
re-read on every phone refresh; any changed identity is opened, validated, and
hashed again before it can be advertised.

The macOS catalog publishes a mobile rendition rather than blindly copying the
entire Workshop directory. The native host renders Image, Video, Web, and Scene
projects through an isolated phone-shaped engine path and transfers the bounded
result plus a synthesized `project.json`. The authored or Workshop preview may
be catalog artwork, but it is never substituted for a failed engine rendition.
The manifest retains the desktop `type` for presentation and adds
`mobileType` plus `mobileOptimized=true`; the installed phone project uses the
mobile type. Packed Scene assets, shaders, Web runtimes, unused dependencies,
and Application projects are never copied to iOS.

The native Mac additionally supports authenticated
`POST /v1/renditions/preview` with `{"itemId":"…"}`. It renders a fresh,
desktop-shaped, uncropped representative JPEG (maximum 4096 pixels and 12 MiB)
for Wallpaper Studio, allowing the phone to pan into areas that the installed
portrait necessarily omitted. The response uses `Cache-Control: no-store`, is
not added to the manifest, and is serialized with mobile rendition work. This
is an optional protocol-v1 capability: the Node bridge and older Mac builds may
return 404, in which case iOS visibly falls back to its limited local portrait.

`POST /v1/requests` persists the numeric Workshop ID before any optional Steam
action. If this Mac has a user-provided Steam Web API key in Keychain, Keira
best-effort fetches the item's public details, requires consumer app ID `431960`,
and then asks Steam's experimental subscription endpoint to subscribe. A
missing key or Steam failure never loses or rejects the persisted mobile
request. Steam remains responsible for authorization and downloading, and the
Workshop page remains the supported fallback.

The mobile app follows a complete-project request as one visible job. It polls
the authenticated `GET /v1/requests` record while the Mac is waiting for Steam,
starts the bounded file transfer automatically when `available` becomes true,
and then reports byte progress, verification, and installation. The phone
shows indeterminate progress while waiting for Steam and exact byte progress
during transfer. The Mac can send transfer notifications. Pairing settings
do not display a request history.

The dependency-free Node implementation under `Companion/` retains the same
HTTP/file protocol as a Windows bridge and development fixture. It is not
required or launched separately by the macOS Keira application.
