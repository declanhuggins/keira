# Wallpaper Editor for Mac

Open **File → Wallpaper Editor…** (⇧⌘E). Keira opens a separate, resizable window. The editor starts with Northern Lights, a two-layer example with a procedural aurora and keyframed stars. Press Play to see it. Editing does not change the live desktop.

## Work on the canvas

Use **Edit** to position layers with pointer parallax turned off. Switch to **Interactive** to test pointer interaction inside the preview. This hides the editing handles and keeps mouse drags from moving layers. Switching modes leaves the saved camera settings and desktop unchanged.

Pinch to zoom around the pointer, scroll with two fingers to pan, or turn the mouse wheel to zoom. Press ⌘0 to fit the canvas. In a packed Scene, **Fit All Layers** (⇧⌘0) includes off-canvas handles and known bounds. Select an offscreen layer or right-click it and choose **Show in Canvas** to locate its origin. For example, you can drag a leaf emitter from above the frame even though the renderer only draws particles inside the frame. In a Web draft, choose **Show All Origins** for a wider view.

Drag rows in **Layers** to change the stacking order. Right-click a row and choose **Solo Layer** to preview it in isolation. **End Solo** returns to the full composition. Solo is temporary and leaves saved visibility unchanged.

In Edit mode, use ⌘C, ⌘X and ⌘V to copy, cut and paste layers within the open project. Use ⌘D to duplicate, Delete to remove, ⌘Z to undo and ⇧⌘Z to redo. With the canvas focused, arrow keys nudge a layer one unit, or ten with Shift. Text fields retain their usual shortcuts.

## Edit a downloaded wallpaper

Right-click an installed wallpaper in the library and choose **Edit a Copy…**. The same action appears in the inspector’s More menu. Use wallpapers you have permission to edit.

- **Packed 2D Scenes** open in a layer editor. When Scene playback is enabled, the canvas streams the edited project from a separate, muted renderer. It leaves the desktop alone. SceneScript, desktop interaction and audio capture stay off. The editor keeps the current frame visible while the helper prepares changes and skips intermediate edits if you drag faster than it renders. Changing the scene can restart an animation. Complex projects and shared assets can take longer to load.
- Select a layer in the list or click its handle on the canvas. The handles show its base transform. Use **Move**, **Scale** or **Rotate**, or enter exact values in **Transform**. A child layer's coordinates are relative to its parent. Authored scripts, animations and property bindings may override a base value. In **Use Manual Values**, enable an individual field to replace its script or property binding in the saved copy.
- **Add Layer** imports a PNG or JPEG or adds text. Image imports are limited to 64 unique images, 48 MiB and 80 megapixels total. Text supports size, tint, anchor and alignment. The controls below the list reorder, duplicate or remove layers. Layers with children and the final layer cannot be deleted. Undo restores the previous stack. **Reset Layer** restores an original layer.
- **Effects** edits the parameters authored in effect passes and inline material passes. Add stock effects or reuse an effect from the scene, rearrange the stack and adjust available constants. **Use Constant** replaces the selected parameter’s binding in the local copy. Other bindings remain. Effects that depend on shared assets require the relevant files and support from the selected renderer.
- The stock effect menu includes Cloud Motion, Water Waves, Water Ripple, Water Overlay, Water Caustics, Cursor Ripple, Light Shafts, Shimmer and Glitter. A new Shake uses a uniform direction until the layer supplies a painted mask. Effects that need scene-specific maps, such as Depth Shimmer, can be edited on imported layers. Keira does not generate depth maps.
- For [text](https://docs.wallpaperengine.io/en/scene/assets/text.html) and [image](https://docs.wallpaperengine.io/en/scene/assets/image.html) layers, explicitly disabling HDR hides the inactive brightness control. The saved value is preserved if HDR is enabled again.
- On particle layers, edit emission, time scale, speed, size, lifetime, brightness, opacity, tint and any existing instance [control points](https://docs.wallpaperengine.io/en/scene/particles/component/control_point.html) from 1 to 7. Point 0 follows the origin. Pointer-locked points follow the cursor during playback. Editing one layer leaves other instances of the same system unchanged. Sound layers have clip, volume and playback settings. Test audio by applying the saved copy.
- **Save Copy to Library** adds a new Scene under **My Wallpapers**. Apply it like any other wallpaper. Choose **Edit a Copy…** on the saved version to revise it. Each save creates another independent version. The library tile keeps the original preview art.
- **Images and MP4s** become a single media layer in a draft. You can move the entire frame and add overlays. Objects baked into a frame cannot be separated. **Keira Web exports** with a local `Source.keira` reopen as editable drafts. Use **Export & Add…** to put these in your library. Save outside Steam-managed folders.

Keira snapshots packed projects at open and saves under `~/Library/Application Support/Keira/ImportedWallpapers` with a new local ID and no Workshop subscription. Steam updates and unsubscribing leave these copies alone. A Scene can still depend on shared Wallpaper Engine assets and renderer support. Personal playback settings for the original stay with that library item.

## Make a wallpaper

1. Choose **Draft → New Blank Wallpaper…**. Set the title, background, pixel dimensions, loop duration and content rating in the inspector. Deselect layers to reach the canvas settings quickly.
2. Drop an image or MP4 on the canvas, or use **Add Layer → Import Media or Model…**. Add text, a clock, geometric shapes, particles and fragment shaders from the same menu. The first row paints on top. Drag rows to reorder or use the arrow buttons. Hide and lock foreground layers to edit the layers behind them.
3. Pause and drag a layer to reposition it. Drag its lower-right handle to resize around the center. The inspector accepts exact values. Positions and extents are percentages of the canvas. Rotation uses degrees. Change blend, glow, pointer parallax and audio pulse independently per layer.
4. To animate a transform, select the layer and add a key on the timeline. Scrub forward, then change position, size, angle or opacity. Once the layer has a key, these changes automatically create or update a key at the playhead. Drag a diamond to retime it. Click it to jump there, change its outgoing curve or remove it. Use Linear for constant speed, Smooth to ease in and out, and Hold to cut to the next value. Match the first and last poses for a seamless loop.
5. Use **Save** (⌘S) for a portable `.keira` draft. **Draft → Open Draft…** restores it. **Export & Add…** creates a fresh folder, reveals it in Finder and registers that folder in the library. Export again to create another version. Keira never replaces an existing export.

### Effects and interaction

- **Particles** include stars, rain, snow and embers. Adjust count, radius, speed, wind, tint and glow. To reuse any animated layer as a preset, choose **Draft → Save Selected Layer As…**. Use **Add Layer → From Draft…** to bring its layers, media and keyframes into another project. Timing scales to the receiving canvas's loop duration.
- **Images and video** support Waves, RGB Split and Desaturate. A second image layer can serve as an alpha, luminance or inverted luminance mask. Hide the mask layer to see just the result. The mask samples the image at the target layer's UV coordinates. Deleting the last copy of its source clears the mask.
- **Fragment shaders** use GLSL ES 3.00. Edit the body of `main()` and assign RGBA to `fragment`. The player supplies `uv`, `pointer` and `resolution` as `vec2`, `color` as `vec3`, and `time` (seconds), `phase` (radians per loop) and `beat` as floats. Media effects also have `sampler2D source` and `float strength`. Use Apply to compile. The canvas displays compilation errors. Trust the creator before opening a draft with custom GPU code.
- **3D models** support OBJ face geometry and embedded, uncompressed GLB 2 triangle primitives. Keira normalizes geometry, computes flat normals and adds directional shading. Adjust tint, tilt, yaw and turns per loop. Set turns to zero for a static view.
- **Audio pulse** scales the selected layer and drives its shader beat. The toolbar can simulate a beat during preview without recording. Exported wallpapers with reactive layers use the host's audio listener. The editor never enables audio capture. **Expose visibility** adds a playback checkbox for a layer. Exports also include an animation speed control.

## Sources and output

Use **Draft → Import Wallpaper Project…** for a project you have permission to edit. Choose its local `project.json`. Packed Scenes use the layer editor described above. Image and video projects need media directly beside the manifest. Loose 2D scenes can import static text, directly referenced source images and model/material references backed by local PNG or JPEG files. The importer uses the orthographic canvas size and static layer data. It reports skipped layers before creating a draft. This is a partial conversion. Original projects stay unchanged.

Each draft export is a Web wallpaper with `project.json`, a self-contained offline `index.html`, a preview JPEG and an editable `Source.keira`. To revise an export, open its draft. The exported folder includes your source media and shaders. Share it only when you can redistribute those assets. Imported video is embedded in full and plays muted. Use browser-compatible MP4, such as H.264. The loop duration controls animation. Video playback loops at the clip's own duration.

The SwiftUI editor and standalone Web project use the same Canvas 2D and WebGL 2 player. The preview has a nonpersistent WebKit data store, denies external navigation and embeds media as data. It sends scene changes independently of the larger media payloads. Exports retain Keira's normal offline Web wallpaper restrictions. Opening a Web draft does not start the separate Scene renderer, run SceneScript or invoke Steam.

## Animating a packed Scene

Select a visual layer and choose **Animation → Property**. A diamond identifies an existing track. For a new track, click **Add Animation**. For example, choose **Position** and **X**, move to frame 30, click **Add Key** and enter an offset of 100. At 30 FPS, the layer moves 100 scene units to the right in one second. New position, rotation and scale keys are offsets from the layer's base transform. New opacity keys use values from 0 to 1.

Click a diamond or use the arrow buttons to select a key. **Move to Frame** changes its timing. **Into Key** controls how the preceding segment reaches the selected key. Linear moves at constant speed, Smooth eases at both ends, and Hold waits until the final frame. Imported custom Bézier tangents are preserved unless you change the curve. X and Y have independent keys. Choose Loop, Reverse at End, Once or Time of Day for playback.

Turn on **Preview Frame** to hold just the selected property at the frame under the slider. Other tracks continue playing. Turn it off to resume that animation. Saving retains the complete track. The inspector edits exported channel timelines with up to 4,096 keys across all axes per property. Scripted properties, linked timelines, event tracks and unrecognized animation formats stay intact.

## Current limits

- A draft allows 64 layers, 240 transform keys per layer, 12 GPU layers, four video layers, 48 MiB of imported media, 80 megapixels of embedded stills and 100,000 triangles. Individual OBJ and GLB inputs are limited to 16 MiB. Images are converted to PNG or JPEG with orientation applied. The draft limit is 78 MiB.
- WebGL 2 is required for shaders, texture masks and 3D geometry. The player caps render resolution at 16 megapixels. Display scaling fills the viewport and crops the edges when the aspect ratio differs.
- The [Wallpaper Engine editor](https://docs.wallpaperengine.io/en/scene/overview.html) also covers native scene packaging, advanced particle components, path and bone animation, scripting, and 3D materials, rigging and physics. For packed 2D Scenes, the editor reads the selected JSON inside the package and updates only the edited fields in a private copy. It preserves other package entries, including `.tex` textures. It requires a 2D projection, at most 2,048 objects, a Scene JSON up to 16 MiB, and a project tree up to 8 GiB and 20,000 entries without links. Packed editing does not include authoring custom shader source, complete particle systems, SceneScript, bones, paths, 3D rigging or physics. It cannot import FBX or publish directly to Steam Workshop. GLB node transforms, materials, skins and animation are omitted. Use flattened geometry.
- The host tests run with `swift test --filter WallpaperEditorTests`. They cover draft validation, file containment, editing, scene conversion, model import and offline Web playback.
