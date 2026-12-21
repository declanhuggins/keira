# Keira licensing

Keira’s native application sources, the [Swift scene renderer](KeiraRenderer/),
the desktop bridge, screen saver, companion and build tools are supplied under
the [MIT license](LICENSE). The experimental wallpaper extension includes
MIT-licensed adaptations from [Phosphene](https://github.com/kageroumado/phosphene)
by kageroumado. Preserve [its copyright and permission notice](NativeWallpaperExtension/PHOSPHENE-LICENSE)
along with Keira’s. Both notices are included in the app and extension builds.

## Source and distribution boundaries

- The stock material implementations in `KeiraRenderer/Sources/SceneDrawing` are Keira's MIT Swift and Metal code. Shader-pair hashes identify supported input layouts. The native source package does not include Wallpaper Engine shader text, project assets, reference frames or the external renderer. Keep local comparison captures outside the package.
- `python3 script/source_archive.py --output dist/Keira-MIT-source.tar.gz` packages the native working tree, including uncommitted native files. Create `dist/` first. It omits Git history, the website, build products, and local configuration. The checks catch known external paths, unexpected file types, non-MIT SPDX tags, missing notices, symlinks and private keys. Review provenance on every import. A file scan cannot determine authorship.
- Releases select the in-tree Swift renderer. A developer can still select the external compatibility helper locally. That older helper remains GPL-3.0 with its original Apache and third-party notices. The helper, its patches and its toolchain are excluded from this source package. An app built with that helper is a mixed-license build. Keep its exact source, modifications and notices with it. Earlier Git revisions retain their original terms.
- The default release omits the automatic updater. The optional [Sparkle build](https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE) includes additional third-party components and ships their notices in `Contents/Resources/Sparkle-LICENSE`. Its binary has additional terms.
- Optional [DepotDownloader](https://github.com/SteamRE/DepotDownloader/tree/DepotDownloader_3.4.0) and FFmpeg executables run separately. Keira does not package or link them. User-initiated DepotDownloader installations retain the upstream license.

## Font rendering

Portions of this software are copyright © 2026 The FreeType Project
(https://freetype.org). All rights reserved.

The renderer build script compiles a subset of FreeType 2.15.0 under the
FreeType License. The [preparation script](script/prepare_scene_fonts.sh)
pins and verifies the source archive. Its build configuration selects
TrueType and OpenType outlines and disables compressed font support. The
original source is kept outside the native source archive. Renderer builds
using FreeType include the distribution's license in
`Contents/Resources/Licenses/FreeType-LICENSE.txt`. The C drawing code
in `KeiraRenderer/Sources/SceneFontRaster/` is Keira's MIT-licensed code.
No Wallpaper Engine font files are distributed.

## Media and other assets

Steam, Wallpaper Engine, shared assets and Workshop content are separate user
inputs. Their creators retain their rights. The [preview credits](docs/WEBSITE_SCENE_PREVIEWS.md)
identify the artists, photographers and creators behind local comparisons.
Permission for public promotional use has not been verified.

The website and design previews are outside the native source package.
Archived previews include Archivo Black, Barlow Condensed, Bricolage Grotesque,
DM Serif Text, IBM Plex Mono and Instrument Serif subsets. Keep the SIL Open
Font License 1.1 texts and copyright notices beside those files in
`Design/Website/Archive/public/designs/fonts/`.
