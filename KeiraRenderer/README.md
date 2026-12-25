# Keira scene renderer

This Swift 6 package targets macOS 14 and later. It is distributed under the
[Keira MIT license](../LICENSE) and uses the local [shared filter package](../Sources/Package.swift). It has no third-party Swift package dependencies.

The [renderer build script](../script/lib/build_scene_renderer.sh) also builds
[FreeType](../LICENSING.md#font-rendering) for hinted scene labels. The
first build fetches a pinned source archive and verifies its SHA-256.
Build products and the download stay in `.build/scene-fonts`. For an offline
build without the cache, set `KEIRA_SCENE_FONTS=coretext`. Direct SwiftPM
builds use Core Text. Run the scripted renderer tests to exercise both the
hinted rasterizer and its fallback.

- [SceneInput](Sources/SceneInput/) validates and reads projects, packages, local assets and textures.
- [SceneDrawing](Sources/SceneDrawing/) evaluates layers at a specific time and composes Metal and Core Image passes on one queue.
- [KeiraSceneProvider](Sources/KeiraSceneProvider/) presents frames with Metal and implements Keira's host protocol. Fixed-size previews and exports run without an NSApplication.

## Playing a Scene

Keira opens self-contained projects without Steam. It uses [shared assets](../docs/STEAM_DOWNLOADS.md#shared-scene-assets) from Wallpaper Engine when available. The Mac app starts a helper for each assigned display and waits for the first frame before marking a wallpaper active.

The [feature map](../docs/SCENE_FEATURE_COVERAGE.md) lists supported effects, models, timelines and interactions. The [renderer architecture](../docs/SCENE_RENDERER_COMPONENT.md) describes GPU scheduling, memory limits, material handling and compositing. The [SceneScript interpreter](SCENESCRIPT.md) runs supported bindings only when the user enables scripts.

## Development

From the repository root, run `swift test --package-path KeiraRenderer` for the package tests or `./script/lib/build_scene_renderer.sh test --configuration Debug` to include the signed helper. See [Developing Keira](../docs/DEVELOPMENT.md) for the Mac app and toolchain.

## Format references

Public references include [texture format notes](https://github.com/shlTou/we-tex-extract/blob/main/docs/FORMAT.md),
[RePKG format documentation](https://github.com/notscuffed/repkg),
[scene layers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILayer.html)
and [timelines](https://docs.wallpaperengine.io/en/scene/timeline/introduction.html).
These are references for file layouts and behavior. The tests build their own fixtures.
