# Using Keira

[Install Keira](../README.md#get-keira) · [Wallpaper compatibility](COMPATIBILITY.md) · [Get help](../README.md#support)

To try Keira without Steam, choose a built-in wallpaper in the Library and press **⌘Return**. If the Library doesn’t show Apple’s wallpapers, turn on **Show macOS wallpapers** in **Settings → General**. You can also [import a video](LOCAL_VIDEO.md).

Already using Keira? [Customize a wallpaper](#preview-and-customize-a-wallpaper) · [Set up displays](#wallpapers-on-each-display) · [Check for updates](STEAM_DOWNLOADS.md#checking-for-updates)

## Your first Workshop wallpaper

1. Open **Discover → Wallpapers** and search for a wallpaper or paste its Workshop link. You can browse as a guest. If Discover is hidden, turn on **Show Discover in the sidebar** in **Settings → Steam Workshop**.
2. Choose **Download**. [Sign in with Steam Guard](#download-a-local-copy-without-the-steam-desktop-app) with a Steam account that owns Wallpaper Engine. Shared assets are optional for self-contained projects.
3. If a wallpaper needs shared assets, open **Settings → Scene Wallpapers**. Choose **Install from Steam…** or select your existing Wallpaper Engine `assets` folder. [What are shared assets?](STEAM_DOWNLOADS.md#shared-scene-assets)
4. Select the wallpaper in **Library**. Press **⇧⌘P** to preview it in a window or **⌘Return** to apply it to your desktop.

If a wallpaper looks different from the Workshop preview, check [compatibility](COMPATIBILITY.md). New installs enable SceneScript and audio-responsive visuals. You can turn either off in **Settings → Scene Wallpapers**. Web wallpapers have their own audio response switch in **Settings → Playback**. Sharing Now Playing details is off by default.

Already have the files? [Import the project](#use-an-existing-workshop-download) and continue from step 3.

## Discover and the library

The Library starts with **Date Subscribed** in descending order. Wallpapers with known Steam subscription dates appear newest first, followed by wallpapers without a date. Discover and its recommendations are visible by default. You can hide either in **Settings → Steam Workshop**.

**Discover** searches Steam Workshop. **Library** shows the wallpapers available on your Mac. Select a wallpaper to see its details. Use the heart to add it to Favorites. A colored outline marks the selection, while a playback badge shows which wallpaper is running.

If you can’t find an item in Discover, paste its Workshop link or ID into search. Clear **Approved** under **Features** to include projects without the gold trophy. With **Hide mature content** on in **Settings → General**, only items rated Everyone appear in Discover.

In narrow windows, open **View Actions** for controls that no longer fit beside Search.

Open **Workshop Collections** to browse public Steam collections. Double-click a collection to see its wallpapers. Use **⌘[** and **⌘]** to move through pages. Collections you create in Keira stay in your Library.

In **Settings → Steam Workshop**, choose how you want to browse.

- **Guest** searches public listings and pauses saved Steam connections.
- **Steam** uses one Steam Guard sign-in for subscriptions, wallpaper downloads and shared Scene assets. Choose **Subscribe** to follow a wallpaper on Steam or **Download** to save an independent copy.
- **API Key** uses your Web API key for creator profiles and subscriptions. Keira keeps the key in Keychain. To download files in this mode, use your Steam account.

Steam receives your searches. With **Personalize topics from my library** enabled, Keira chooses keywords from your installed Workshop items on your Mac and sends those queries to Steam. In API Key mode, Keira may also send nearby Workshop item IDs to Steam to look up creators.

For translated titles, descriptions and property labels, choose a language in **Settings → Translation**. Translation runs on your Mac. Library search matches both the original and translated titles.

## Download a local copy without the Steam desktop app

Choose **Download** on a Workshop item or open **Settings → Steam Workshop**, select **Steam** and choose **Sign In…**. Choose **Continue to Steam** and scan the QR code in Steam Guard with the account that owns Wallpaper Engine. Approve only a sign-in you started for **Keira on Mac**.

Keira keeps your sign-in in Keychain. If you already connected Local Downloads with Steam Guard, select **Steam** to use that account for both subscriptions and downloads. If you previously signed in only through the embedded browser or the old download helper, sign in once with Steam Guard.

**Sign Out** removes the saved Steam sign-in from this Mac and leaves downloaded wallpapers and Steam subscriptions intact. To pause access and keep the sign-in, choose **Guest**.

Use **Settings → Steam Workshop → Wallpaper Updates → Check Now** to [look for updates](STEAM_DOWNLOADS.md#checking-for-updates). Checking leaves your local copy intact.

## Downloading your Steam subscriptions on this Mac

If you want the Steam desktop app to keep subscriptions up to date, open **Settings → Steam Workshop → Sync subscriptions in Steam**. Choose **Set Up…** or **Repair…** and follow the instructions. This experimental method uses the Steam console to download Windows files. It does not run Wallpaper Engine on your Mac. Restore the Steam platform setting to macOS after the downloads finish.

Choose **Subscribe** in Discover to add an item to your Steam subscriptions. If it hasn’t appeared in the Library, check Downloads in Steam and press **⌘R** in Keira when the transfer finishes. Unsubscribing can remove the files Steam manages.

## Use an existing Workshop download

Keira scans your Steam libraries for completed Wallpaper Engine downloads. For a project stored elsewhere, choose **File → Import Wallpapers…** and select the project folder or its `project.json`. Keep that folder in place.

## Preview and customize a wallpaper

Select a wallpaper and open **Wallpaper Properties** in the inspector. The available controls depend on the project. Use **Presets** to save different versions of your settings. **Settings → Playback** sets the default scaling and audio for wallpapers that use those defaults.

To try a wallpaper full screen, choose **Wallpaper → Start Interactive Saver**. Press Escape to exit. This preview leaves your Mac unlocked.

For layer edits, right-click a supported 2D wallpaper and choose **Edit in Wallpaper Editor…**. To start a new wallpaper, choose **File → Open Wallpaper Editor**. See the [editor guide](WALLPAPER_EDITOR.md) for layers, keyframes and effects, or [export a wallpaper for your phone](MAC_WORKFLOWS.md#phone-exports-from-mac).

### Image filters

Open **Wallpaper Properties → Color Options → Image Filter**. Click a tile or use the arrow keys to try a filter. Press Return to keep it or Escape to restore the previous setting. Adjust **Filter Strength** or choose **None** to clear the filter.

## Wallpapers on each display

Open **Settings → Displays** and choose **Different for each display**. Use **Assign** next to each screen to choose a wallpaper or collection. Enter a profile name and choose **Save Layout** to reuse those assignments later.

For built-in macOS pictures with light and dark versions, open **Wallpaper Properties → Appearance** to follow macOS or keep one version all day.

## Selecting wallpapers and organizing collections

Command-click individual wallpapers or Shift-click a range. Press **⇧⌘N** to create a collection from the selection, or drag it onto an existing collection in the sidebar. Removing an item from a collection leaves it in your Library.

Choose a collection at the bottom of the Library and click **Play** to rotate through it. Right-click the collection in the sidebar to edit it. Drag wallpapers into order, then use **Playback & Schedule** to set how often they change. A daily time window can hold one wallpaper or use a different interval. Time windows can’t overlap.

Each display follows its assigned collection’s schedule. For changes at sunset, in Dark Mode or when a Focus starts, see [Automation and Shortcuts](MAC_WORKFLOWS.md#automation-and-shortcuts).

## Share a wallpaper

Right-click a wallpaper in the Library and choose **Share…** to send a copy via AirDrop, Messages or another service. To keep a file in Finder, [export the wallpaper](WALLPAPER_SHARING.md#send-or-save). Only share files you have permission to distribute. **Copy → Workshop Link** sends someone to the original listing.

Double-click a `.keirawallpaper` file to import it. For ZIP files, use **File → Import Wallpapers…**. Opening a file leaves your desktop unchanged. A self-contained Scene opens without Steam. If it uses [shared assets](STEAM_DOWNLOADS.md#shared-scene-assets), the recipient supplies those separately. See [what the file includes](WALLPAPER_SHARING.md).

## Menu bar

Click the Keira icon to check what’s playing. Choose a thumbnail to apply it, or choose a collection and press **Play**. **Stop Rotation** leaves the current wallpaper running. Choose **More → Stop Live Wallpaper** to stop playback too.

On a new install, wallpapers respond to the mouse and keep playing on battery power. They pause on a display when windows cover at least 60% of it. Low Power Mode has its own pause rule.

If a wallpaper pauses unexpectedly, check **Settings → Playback** and [Application Rules](APPLICATION_RULES.md). Choose **Resume** to play until the current rule ends. Choose **More → Use Playback Rules** to restore it sooner. **Settings → Performance** lets you change frame rate and rendering quality.

## Keyboard navigation

| Action | Shortcut |
| --- | --- |
| Search Library, Discover or Settings | ⌘F |
| Refresh the current browser | ⌘R |
| Select the previous or next wallpaper | ⌥⌘← or ⌥⌘→ |
| Preview in a new window | ⇧⌘P |
| Apply the selected wallpaper | ⌘Return |
| Back or Forward in Discover and Settings | ⌘[ or ⌘] |
| Show or hide the Library sidebar | ⌃⌘S |
| Show or hide the Library inspector | ⌥⌘I |
| Switch between full and compact views | ⇧⌘B |

See **Settings → Keyboard Shortcuts** to configure global shortcuts.

## Current compatibility

| Wallpaper | Playback on Mac |
| --- | --- |
| Scene | Playback is on by default. Some projects need shared assets. Some effects and scripts may differ or be missing. |
| Image | Includes still pictures and supported dynamic macOS wallpapers. |
| Video | Includes MP4, M4V, MOV and Apple Aerials. Some formats require [FFmpeg](LOCAL_VIDEO.md). |
| Web | Plays local HTML, CSS and JavaScript with [restricted network access](WEB_WALLPAPER_NETWORK.md). Web Workers are disabled. |

## Screen saver and Lock Screen

To animate your Lock Screen, turn on **Sync Lock Screen and screen saver** in **Settings → Lock Screen & Saver** and apply a wallpaper. Open **System Settings → Wallpaper**, select **Keira**, then turn on **Show as Screen Saver**. You only need to select Keira once. macOS controls when the animation runs.

If Keira isn’t listed, check **Troubleshooting** under **Lock Screen & Saver**. The included [standalone screen saver](../ScreenSaver/README.md) can also show pictures and muted videos. It uses a still for interactive wallpapers.

## Web wallpaper services

For music wallpapers, enable **Settings → Wallpaper Access → Share media metadata** and choose your players. Browsers can publish titles and artwork from private windows. Review [Now Playing and privacy](WEB_WALLPAPER_NETWORK.md#system-now-playing) before including them. Control synced lyrics and album artwork separately for each wallpaper.
