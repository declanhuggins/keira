# Steam downloads on Mac

You can browse Steam Workshop as a guest in **Discover**. To download a
wallpaper, choose **Download** and sign in with a Steam account that owns
Wallpaper Engine. With [Local Downloads](MAC_GUIDE.md#download-a-local-copy-without-the-steam-desktop-app),
you can save a copy in your Library without subscribing or installing the Steam desktop app.

## Shared Scene assets

You can open a self-contained Scene in Keira without Steam or Wallpaper Engine.
Keira provides basic layers, solid textures and common particle shapes. When
shared files are absent, it generates noise and clouds locally. Grain and light
patterns may vary. Some artists also use textures,
fonts or effects stored separately in Wallpaper Engine. If Keira reports a missing
resource, check that you received the complete project. For shared files, you can
choose **Install from Steam…** in **Settings → Scene Wallpapers** or select
an existing Wallpaper Engine `assets` folder there.

Once the assets are ready, select the wallpaper in your Library and press **⌘Return** to apply it.
[Scene compatibility](COMPATIBILITY.md) varies by project.

### What Keira downloads

Keira reuses your Local Downloads sign-in or asks you to set it up with
Steam Guard. For shared assets, it requests the Windows depot’s
`assets/` tree for app 431960 excluding the editor models in `assets/datasets/`.
Playback uses the exported artwork. Existing asset folders are left intact.
Keira selects these files using the pinned
[DepotDownloader file filter](https://github.com/SteamRE/DepotDownloader/blob/DepotDownloader_3.4.0/DepotDownloader/Program.cs#L90-L123).
Keira validates the tree, checks for nonempty materials and shaders, and
selects `~/Library/Application Support/Keira/WallpaperEngine/assets`.
It leaves existing installations and Steam's platform preference untouched.
Scene playback, SceneScript and audio response each keep their existing setting.

The desktop Steam client can still manage subscriptions. The Steam console
instructions under **Sync subscriptions in Steam** apply to that separate
workflow. Installing shared assets alone does not install the Windows desktop
application or sync subscriptions.

## Workshop presets

For local downloads tagged Scene, Web or Video, Keira recognizes the
[single-base preset format](https://github.com/Almamu/linux-wallpaperengine/issues/447).
The manifest identifies a base Workshop item and a set of property values.
Keira checks the public item's ID, app, kind, content rating and size before
asking Steam for the base. Both downloads use the same authorized account.

Keira assembles one independent project under the preset's ID. Only the
base supplies playback content and property definitions. Supported overrides
include booleans, sliders, colors, combo choices, text and local image files.
Keira moves referenced PNG, JPEG, GIF and WebP files into the project under
generated names. WebKit can resolve these names inside its existing read root.
It never treats a preset as permission to read an external file.

Private or unavailable dependencies, nested presets, self references,
multiple dependencies and incompatible formats are
unsupported. Grouped downloads are limited to 8 GiB of reported size.
Published projects must pass the normal checks for size, 20,000 entries,
depth, regular files, links and playable content. The original Workshop
subscription state and existing local copies remain unchanged.

## Checking for updates

In **Settings → Steam Workshop → Wallpaper Updates**, choose **Check Now**
or enable **Check when Discover opens**. Automatic checks run at most once
per 24 hours while Keira stays open. Guest mode pauses checks.

Checks use the Workshop IDs of visible Local Downloads with Steam timestamps
recorded by this version, including their base wallpapers. Requests go to
Steam's public details endpoint in batches of up to 100 IDs. Keira compares
the response to small receipts stored under
`~/Library/Application Support/Keira/WorkshopReceipts`, outside the project.
Folders replaced manually no longer match the receipt. Existing copies without
a receipt and other imports are skipped.

**View Update** opens the Workshop listing. Detection never overwrites local
edits, changes subscriptions or runs downloaded content. Steam continues to
manage updates for its own subscribed copies.
