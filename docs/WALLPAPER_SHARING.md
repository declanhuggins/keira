# Share a wallpaper from Keira for Mac

## Send or save

1. In the Library, right-click a wallpaper or select one and open **More Actions**. For several wallpapers, select them together and right-click one of the selected tiles.
2. Choose **Share…**. Review any files and requirements Keira lists. Choose a destination in the macOS share picker, such as AirDrop or Messages. The available services depend on the Mac and the selected files.
3. To keep files in Finder instead, choose **Save a Copy…**. Select **Keira Wallpaper (.keirawallpaper)** or **ZIP Archive (.zip)** in the format menu. For one wallpaper choose a filename and click **Save**. For several, choose a destination folder and click **Save Copies**. Use a fresh name or folder. Keira keeps existing copies.

Each wallpaper gets its own file. Right-clicking leaves the current selection and desktop alone. For a Workshop page, use **Copy → Workshop Link** separately. Only share content you have permission to redistribute.

## Receive on another Mac

- Double-click a `.keirawallpaper` file in Finder or choose **Open With → Keira**.
- You can also drop the files onto the Keira Library or choose **File → Import Wallpapers…**, select the files and click **Import**. Use these routes for ordinary project ZIPs. Keira leaves the system ZIP handler alone.
- Keira adds an independent managed copy for each import. You can remove the archive after import. Existing content filters still apply. Select the new item and choose **Apply Wallpaper** when ready. Opening the file does not apply the wallpaper or grant access to files, the network, audio or scripts.

## What travels

Both extensions contain an ordinary, unencrypted ZIP. The root holds one standard Wallpaper Engine project. There is no outer wrapper. For example, a project whose manifest selects `gifscene.json` might contain

```text
project.json
gifscene.pkg
preview.jpg
```

A loose Scene keeps its JSON and referenced resources in their original relative locations. Web projects keep the HTML entry, local scripts, styles, fonts and media they reference. Image and Video projects carry the actual media. A declared preview travels with the project. An exported editor Web project can also include its editable `Source.keira` draft when its scene and assets match the embedded player. The `.keira` extension still belongs to editor drafts.

Keira may include `KeiraSettings.json` for portable presentation settings, scalar properties and saved presets. Standard projects work without it. Authored credit, description, content rating and Workshop attribution stay with the project. On archive import Keira records the original Workshop ID as `keiraSourceWorkshopID` in the managed manifest so a copy cannot replace a subscription or inherit its permissions.

For other software, extract the ZIP first and use the project's `project.json` and accompanying files where supported. You can also import that folder into Keira as an existing library location. Folder imports depend on the folder staying in place. Windows compatibility depends on the extracted project. Direct opening of either archive extension in Wallpaper Engine on Windows has not been verified.

## Requirements and limits

- **Steam and Scenes.** Share a complete, downloaded project. For a restricted item or unresolved Workshop dependency, use the Workshop link and obtain the required items through Steam. Keira does not transfer an account, receipt, Steam library, runtime or shared asset depot. Recipients must supply their own [Wallpaper Engine shared assets](STEAM_DOWNLOADS.md#shared-scene-assets) under **Settings → Scene Wallpapers** and enable Scene playback. SceneScript and audio response retain their separate opt-ins.
- **Built-ins.** Keira Aurora travels as a Web project. For Apple Aerials and Desktop Pictures, locate the named wallpaper on the recipient's Mac and obtain any required system download there.
- **External files.** Keira asks before copying a user-selected Web image. It assigns the image a project-relative filename. Reset unsupported local files, directories or texture selections before exporting. Remove personal content from authored files, custom text, presets and embedded media before sharing.
- **Web and custom code.** Keira follows literal local references and shows the file list for review. Code can assemble paths at runtime. If the list is incomplete, cancel and make the required paths explicit. Online services remain subject to the recipient's Web restrictions. Review authored code and packed assets yourself. Automated checks cannot identify every secret in arbitrary project content.
- **Limits.** Use one project per archive, under 4 GiB including ZIP overhead, up to 20,000 files and directories, at most 48 path components and a manifest up to 16 MiB. Import accepts stored and Deflated ZIPs, including a single enclosing project folder. ZIP64, encryption, unsafe paths, links, executable projects, missing required files and malformed packages are rejected. Large projects need free space for temporary copies. Video playback still depends on codec support and may require FFmpeg.

## Verification on Mac

In an isolated Release-configuration build, the Library context menu and **More Actions → Share…** opened the macOS picker with AirDrop, Mail and Messages. Both tests ended by cancelling. No files were sent. **Save a Copy…** produced a ZIP and **Save Copies** produced two separately named Keira wallpapers. Finder identified both as **Keira Wallpaper**. Double-clicking the selected pair imported both. **File → Import Wallpapers… → Import** added the ordinary ZIP. The desktop stayed unchanged.

The sharing tests use synthetic projects and Keira Aurora. They remove the sender’s project and the transferred file before checking recipient rendering, exercise duplicate imports, verify `unzip` and existing folder discovery, and reopen the editor draft. For Scene frame checks, set `KEIRA_SHARING_TEST_RENDERER` to the absolute path of a built MIT `KeiraSceneRenderer.app` when running `swift test --filter WallpaperSharingTests`. Without it, the Scene cases verify the imported projects and skip frame generation. The synthetic Scenes use self-contained assets. Actual Steam downloads, transfers between physical Macs and third-party receiving services were outside this test.
