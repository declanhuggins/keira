# Mac wallpaper controls

## Menu bar

- **Keira → Settings…** (⌘,) opens Settings. Use ⌘F to search, Return to open the first result, and Escape to clear a query.
- **File** creates a collection from the current selection (⇧⌘N), opens the Wallpaper Editor (⇧⌘E), imports wallpapers and adds library folders. Select a wallpaper to see its file, Workshop and export actions. With the editor in front, File offers draft commands or **Save Copy to Library** for a packed Scene.
- **Edit** searches the Library, Steam Workshop or Settings (⌘F). In the editor, use Edit to add, duplicate or delete layers in a draft or Scene.
- **View** switches between Library (⌘1), Discover (⌘2 when enabled) and Favorites (⌘3). Use it to sort, refresh the current browser (⌘R), toggle the compact browser (⇧⌘B), or show the sidebar, inspector and collections. In Discover and Settings, go Back (⌘[) or Forward (⌘]) through the pages you’ve visited.
- **Wallpaper** applies and previews the selection, organizes favorites and collections, and controls playback. Select multiple wallpapers for batch actions.
- **Window → Keira Library** brings the Library forward or reopens it. **Help** opens the guide, support page and renderer log.

## Preview and interactive saver

Choose **Wallpaper → Preview in New Window** (⇧⌘P), or Control-click a library item. Each window owns its muted playback session. Minimizing pauses it and closing releases it. Scene previews request a separate 1280×720 offscreen surface and respect Scene playback and SceneScript preferences. The app validates the renderer readiness token, process ID, pixel dimensions and BGRA format before displaying frames.

**Wallpaper → Start Interactive Saver** opens the selected wallpaper on the active display in an unlocked app window. Press Escape or switch apps to leave. Enable interaction in playback settings for pointer-responsive Scenes. Only events in the preview window are forwarded to that Scene. Web content stays inside the local WebKit host. Audio capture and media integration stay off in previews.

This mode does not lock the Mac, intercept system unlock input or start on an idle timer. [Keira.saver](../ScreenSaver/README.md) still loops muted video and shows image fallbacks for Web and Scene content. The [Lock Screen provider](MAC_GUIDE.md#screen-saver-and-lock-screen) can mirror a live Scene separately. Keep the macOS lock timeout configured normally.

## Phone exports from Mac

Select a playable Scene and choose **File → Export** and the format you want. Choose an output folder. A private staging directory becomes a new Keira folder only after encoding succeeds. Canceling or encountering an encoder error discards incomplete media. These exports use the current overrides and presentation, rendered to portrait at 1080×1920 with no sound or interactive inputs.

- **Live Photo** writes a JPEG and 3-second MOV with matching asset IDs and a midpoint still-image track. Import both files together into Photos. Whether iOS animates a particular pair on its Lock Screen depends on the system.
- **Android Video** writes a 10-second H.264 MP4 for a video wallpaper player. Shader effects and animation are recorded into the frames. This does not generate an Android app or an editable Wallpaper Engine mobile package.

## Automation and Shortcuts

Select a wallpaper and choose **Wallpaper → Automate**. Review or remove assignments in **Settings → Automation**. Scheduled changes use the ordinary wallpaper application path. They can stop a playing collection. Hidden, filtered, unavailable and disabled Scene projects are skipped.

- Sunrise and sunset use the [NOAA solar equations](https://gml.noaa.gov/grad/solcalc/solareqns.PDF) with a location saved on this Mac. Choose **Use Current Location** for a one-time approximate location, search Apple Maps for a city, or enter coordinates offline. City searches do not require location permission. The app evaluates changes about once a minute and after wake.
- Appearance rules follow macOS light and dark appearance while Keira runs. If both triggers change together, daylight has priority.
- In **System Settings → Focus**, add Keira as a Focus Filter and choose a wallpaper. A Focus overrides Space changes. When Focus ends Keira restores the active Space or previous wallpaper unless another wallpaper was chosen manually.
- **Assign to This Space Until Quit** uses AppKit's active Space notification and a transparent marker window for this session. It re-applies a wallpaper on desktop changes. It does not change persistent system Space records or render multiple independent desktops simultaneously. Assignments reset on app restart.
- **Set Keira Wallpaper**, **Pause or Resume Keira** and **Next Keira Wallpaper** are App Shortcuts. Use the Shortcuts app, Siri or Spotlight after the system indexes the installed app. Try “Next wallpaper in Keira” with a collection playing. The app exposes a query for eligible wallpapers. It does not index the entire library as Spotlight files.
