# Wallpaper Editor for Mac

Open **File → Open Wallpaper Editor** (⇧⌘E). Keira opens a separate, resizable window. The editor starts with Northern Lights, a two-layer example with a procedural aurora and keyframed stars. Press Play to see it. Editing does not change the live desktop.

When a draft or Scene is active, the **Edit** menu includes Add Layer, Duplicate Layer and Delete Layer. You can duplicate a locked layer, but you need to unlock it before deleting it. Use **View** to play or pause the preview. For a draft, View also controls the inspector, timeline and simulated audio.

## Choose a project

| Project menu | Use it for | Save and reopen |
| --- | --- | --- |
| **New Scene…** | A layered native 2D Scene, starting with a color or a photo | **Save Copy to Library** writes a packed Scene. Choose **Edit in Wallpaper Editor…** to revise it. |
| **New Blank Web Draft** or **New from Northern Lights** | A visual composition with a timeline, masks, audio and WebGL effects | Save a portable `.keira` draft or export an offline Web wallpaper with source. |
| **New Web Source Project** | HTML, CSS and JavaScript with a working example | Export a folder, then import its `project.json` to revise the code. |
| **Import Wallpaper Project…** | A local manifest or a Web project's main HTML page | Keira works on a copy. Review the included files before sharing. |

## Start a native Scene

1. Choose **Project → New Scene…**. Set the title, background and pixel dimensions or choose an image. An image sets the initial size. Change the preset to crop it to a different screen shape. **Match Image** restores its normalized dimensions. Each side can be 64 to 8,192 pixels.
2. Keep **Canvas** at the bottom for the background. Drop an image where you want its center, or use **Add Layer** for images, text and particle systems. Choose Snow, Rain, Embers, Stars or Fireflies and tune the instance in the layer inspector. The project includes its own sprite and particle system.
3. Filter layers by name, kind or object ID. Lock layers to protect them while positioning others. Use **Center on Canvas**, **Fit Image to Canvas** and **Fill Canvas** on supported root layers. Change the image anchor, tint or blend mode in the inspector. Enable **Snap to Canvas** in the zoom menu to align an anchor to the center or an edge. Locks and guides are editing aids.
4. Under **Scene Options**, set the clear color, parallax and shake, or tune bloom and HDR. Set each root layer's parallax depth in **Layer**. Edit mode holds the camera still. Switch to **Interactive** to check the actual motion.
5. Choose **Layer → User Properties → Add Property** to expose visibility, opacity, tint, text or font size when the layer supports it. Give each a label or leave it blank to follow the layer name. Choose the globe beside a control to translate it. Clear a translation to restore the original label for that language. Its current value becomes the default. Turning visibility off in playback settings hides the other generated controls on that layer. Existing scripts, animations and third-party bindings can make a field unavailable.
6. For a photo you started with or added in Keira, choose **Effects → Add Effect → Opacity** or **Tint**, then **Paint Mask…**. Use **Hide** to erase the effect locally and **Reveal** to restore it. With Opacity, set alpha to 1 for full coverage in the white areas. With Tint, the black areas retain the original color. The sheet previews coverage. Check the composed result in the rendered Scene after **Apply**. You can repaint or remove a Keira mask after reopening a saved copy. Custom texture bindings stay intact.

With Scene playback off, a newly created project shows a static layout with images, approximate text and positioning guides. Enable Scene playback in Settings for rendered effects, particles and animation. A fresh Scene uses a current rendered frame for the library thumbnail when available. A stale, solo or scrubbed preview falls back to the starter artwork. Imported Scene copies retain their previous artwork.

### Native paths and lights

Choose **Add Layer → Path**, then **Edit Path…**. The editor starts with an orbit. Drag a point, click to append one, remove a selected point, switch between straight and smooth spans or turn off **Closed**. The path has its own position, rotation and scale. Select a separate image, text or particle layer. Under **Path Motion**, pick the path to follow and set its travel time, playback mode and tangent alignment. The follower’s position becomes an offset from the path. Choosing **None** restores its previous position. Several layers can share one path. Imported paths with custom handles or animated knots keep their original data.

**Add Layer → Light** adds a point, directional, spot or tube light. Use the inspector to set color, intensity, depth, falloff and applicable direction or cone values. Lights affect meshes with lighting enabled. For a flat image use a tint, bloom or material effect instead. Up to 16 lights can be added to a Scene.

### Particle components

On a Keira particle layer, choose **Particle System → Edit Components…**. Set a sprite and renderer style, emitter shape and rate, then vary size, velocity and color at birth. Operators adjust movement or appearance over each lifetime. Try a vortex with a sprite trail or trigger a child burst on death. You can edit one emitter with one control point and one optional generated child. For a compatible imported layer, **Replace System…** builds a separate local system. Copies of the original system keep their previous files and instance settings.

### SceneScript

Choose an available layer property under **SceneScript → Bind Script…**. Start from a field template, edit the source, use **Complete** or F5 for names and choose **Check Syntax**. Syntax checking parses the code without running it. The preview uses fallback values. Saved scripts run only when the selected Scene provider supports them and you enable SceneScript in Settings. Keep individual scripts within 16 KiB and the whole Scene within 64 scripts and 128 KiB of inline script text. A property already controlled by another binding may be unavailable.

## Work on the canvas

Use **Edit** to position layers with pointer parallax turned off. Switch to **Interactive** to test pointer interaction inside the preview. This hides the editing handles and keeps mouse drags from moving layers. Switching modes leaves the saved camera settings and desktop unchanged.

Pinch to zoom around the pointer, scroll with two fingers to pan, or turn the mouse wheel to zoom. Press ⌘0 to fit the canvas. In a packed Scene, **Fit All Layers** (⇧⌘0) includes off-canvas handles and known bounds. Select an offscreen layer or right-click it and choose **Show in Canvas** to locate its origin. For example, you can drag a leaf emitter from above the frame even though the renderer only draws particles inside the frame. In a Web draft, choose **Show All Origins** for a wider view.

Drag rows in **Layers** to change the stacking order. Right-click a row and choose **Solo Layer** to preview it in isolation. **End Solo** returns to the full composition. Solo is temporary and leaves saved visibility unchanged.

In Edit mode, use ⌘C, ⌘X and ⌘V to copy, cut and paste layers within the open project. Use ⌘D to duplicate, Delete to remove, ⌘Z to undo and ⇧⌘Z to redo. With the canvas focused, arrow keys nudge a layer one unit, or ten with Shift. Text fields retain their usual shortcuts.

## Edit a downloaded wallpaper

Right-click an installed wallpaper in the library and choose **Edit in Wallpaper Editor…**. You can also use the ellipsis beside the heart in the inspector. Edits are saved as a new wallpaper. Use wallpapers you have permission to edit.

- **Packed 2D Scenes** open in a layer editor. When Scene playback is enabled, the canvas streams the edited project from a separate, muted renderer. It leaves the desktop alone. SceneScript, desktop interaction and audio capture stay off. The editor keeps the current frame visible while the helper prepares changes and skips intermediate edits if you drag faster than it renders. Changing the scene can restart an animation. Complex projects and shared assets can take longer to load.
- Select a layer in the list or click its handle on the canvas. The handles show its base transform. Use **Move**, **Scale** or **Rotate**, or enter exact values in **Transform**. A child layer's coordinates are relative to its parent. Authored scripts, animations and property bindings may override a base value. In **Use Manual Values**, enable an individual field to replace its script or property binding in the saved copy.
- **Add Layer** accepts PNG, JPEG, HEIC, TIFF and WebP images, text and particle presets. Added images, painted masks and particle systems share a limit of 64 unique assets, 48 MiB and 80 megapixels total. Text supports size, tint, anchor and alignment. The controls below the list reorder, duplicate or remove layers. Layers with children and the final layer cannot be deleted. Undo restores the previous stack. **Reset Layer** restores an original layer.
- **Effects** edits the parameters authored in effect passes and inline material passes. Add stock effects or reuse an effect from the scene, rearrange the stack and adjust available constants. **Use Constant** replaces the selected parameter’s binding in the local copy. Other bindings remain. Effects that depend on shared assets require the relevant files and support from the selected renderer.
- The stock effect menu includes Cloud Motion, Water Waves, Water Ripple, Water Overlay, Water Caustics, Cursor Ripple, Light Shafts, Shimmer and Glitter. A new Shake uses a uniform direction until the layer supplies a painted mask. Effects that need scene-specific maps, such as Depth Shimmer, can be edited on imported layers. Keira does not generate depth maps.
- For [text](https://docs.wallpaperengine.io/en/scene/assets/text.html) and [image](https://docs.wallpaperengine.io/en/scene/assets/image.html) layers, explicitly disabling HDR hides the inactive brightness control. The saved value is preserved if HDR is enabled again.
- On particle layers, edit emission, time scale, speed, size, lifetime, brightness, opacity, tint and any existing instance [control points](https://docs.wallpaperengine.io/en/scene/particles/component/control_point.html) from 1 to 7. Point 0 follows the origin. Pointer-locked points follow the cursor during playback. Editing one layer leaves other instances of the same system unchanged. Sound layers have clip, volume and playback settings. Test audio by applying the saved copy.
- **Save Copy to Library** adds a new Scene under **My Wallpapers**. Apply it like any other wallpaper. Choose **Edit in Wallpaper Editor…** on the saved version to revise it. Each save creates another independent version. The library tile keeps the original preview art.
- **Images and MP4s** become a single media layer in a draft. You can move the entire frame and add overlays. Objects baked into a frame cannot be separated. **Other Web projects** open in the source editor. **Keira Web exports** with a local `Source.keira` reopen as editable drafts. Use **Export & Add…** to put these in your library. Save outside Steam-managed folders.

Keira snapshots packed projects at open and saves under `~/Library/Application Support/Keira/ImportedWallpapers` with a new local ID and no Workshop subscription. Steam updates and unsubscribing leave these copies alone. A Scene can still depend on shared Wallpaper Engine assets and renderer support. Personal playback settings for the original stay with that library item.

## Make a visual Web draft

1. Choose **Project → New Blank Web Draft**. Set the title, background, pixel dimensions, loop duration and content rating in the inspector. Deselect layers to reach the canvas settings quickly.
2. Drop an image or MP4 on the canvas, or use **Add Layer → Import Media or Model…**. Add text, a clock, geometric shapes, particles and fragment shaders from the same menu. The first row paints on top. Drag rows to reorder or use the arrow buttons. Hide and lock foreground layers to edit the layers behind them.
3. Pause and drag a layer to reposition it. Drag its lower-right handle to resize around the center. The inspector accepts exact values. Positions and extents are percentages of the canvas. Rotation uses degrees. Change blend, glow, pointer parallax and audio pulse independently per layer.
4. To animate a transform, select the layer and add a key on the timeline. Scrub forward, then change position, size, angle or opacity. Once the layer has a key, these changes automatically create or update a key at the playhead. Drag a diamond to retime it. Click it to jump there, change its outgoing curve or remove it. Use Linear for constant speed, Smooth to ease in and out, and Hold to cut to the next value. Match the first and last poses for a seamless loop.
5. Use **Save** (⌘S) for a portable `.keira` draft. **Project → Open Draft…** restores it. **Export & Add…** creates a fresh folder, reveals it in Finder and registers that folder in the library. Export again to create another version. Keira never replaces an existing export.

### Motion paths

Pause and click the curved path button beside **Add Key**. Click to add points over a still of your composition. Drag an existing point to reposition it. **Orbit** replaces the track with a closed ellipse. **Close Path** joins the last point to the first. Choose an outgoing curve for each point. **Path** smoothly follows neighboring positions while size, opacity and rotation interpolate linearly. **Linear** makes a straight segment.

Dragging preserves timing and other transform values. Adding, removing or closing points spaces the keys evenly. **Apply Path** replaces the selected layer's transform track in one undo step. You can retime individual points on the timeline afterward. For individual letters, select a text layer and turn on **Text on Path**. Select Curve, Ellipse or Wave. Set lettering size, bend, tracking and offset. Enable **Align to Tangent** to rotate each character or **Travel Along Path** to move it over the loop.

### Puppet Warp

1. Add an image layer, preferably a cutout with a transparent background. Choose **Create Puppet Warp…**. In **Skeleton**, place the square root and drag bone tips into position. **Add Child** extends the selected chain. Show the mesh and choose 4–48 subdivisions per side. The limit is 24 bones.
2. Automatic weights follow nearby bones. Under **Weights**, paint a selected bone’s influence over the mesh. Set influence to zero to restore automatic weighting locally. **Undo Stroke** returns to the previous canvas edit.
3. In **Animate**, choose a time and drag the tip. Inverse kinematics adjusts the parent chain while preserving bone lengths. Turn it off for a single joint. Add rotation keys at different times, then play or scrub. **Spring** adds a periodic driving force with adjustable stiffness, damping, phase, cycles and angle limits. Set Drive to zero for keyframes alone.
4. **Apply Rig** commits the edit in one undo step. Save the draft or export the Web wallpaper. The same WebGL player skins the image in both. The spring uses a periodic solution so jumping to a frame works without simulating the entire loop.

### Effects and interaction

- **Particles** include stars, rain, snow and embers. Adjust count, radius, speed, wind, tint and glow. To reuse any animated layer as a preset, choose **Project → Save Selected Layer As…**. Use **Add Layer → From Draft…** to bring its layers, media and keyframes into another project. Timing scales to the receiving canvas's loop duration.
- **Images and video** support Waves, RGB Split and Desaturate. A second image layer can serve as an alpha, luminance or inverted luminance mask. Hide the mask layer to see just the result. The mask samples the image at the target layer's UV coordinates. Deleting the last copy of its source clears the mask.
- **Paint Mask…** on an image opens a brush with Hide, Reveal, Size and Amount. Check the overlay, isolated result or grayscale mask, undo strokes, or cancel without changing the project. Apply stores a hidden PNG layer with a maximum long edge of 2,048 pixels. Shared and imported mask images stay intact.
- **Fragment shaders** use GLSL ES 3.00. Edit the body of `main()` and assign RGBA to `fragment`. The player supplies `uv`, `pointer` and `resolution` as `vec2`, `color` as `vec3`, and `time` (seconds), `phase` (radians per loop) and `beat` as floats. Media effects also have `sampler2D source` and `float strength`. Use Apply to compile. The canvas displays compilation errors. Trust the creator before opening a draft with custom GPU code.
- **3D models** support OBJ face geometry, static binary FBX 7.4–7.7 triangle and quad meshes with XYZ transforms, and embedded uncompressed GLB 2 triangle primitives. FBX textures, external links and materials are ignored. For animated FBX files, convert the model to an embedded GLB first. Keira supports embedded GLB transform clips and four skin weights per vertex. Pick a clip or Rest Pose, then adjust playback direction, speed, offset and repeat mode. Turntable rotation is independent of the clip. Set turns to zero to stop it. Geometry uses flat normals and directional shading.
- **Audio pulse** scales the selected layer and drives its shader beat. The toolbar can simulate a beat during preview without recording. Exported wallpapers with reactive layers use the host's audio listener. The editor never enables audio capture. **Spectrum** draws bars, centered bars or a radial visualizer. Set the channel, bar count, gain, spacing and smoothing. **Now Playing** shows track, artist, album, track and artist, or album art. **Fit Square to Height** sizes the artwork. A host must supply an enabled, local PNG or JPEG thumbnail. Keira’s Mac media provider currently supplies text, so use fallback text for missing artwork. The editor uses synthetic audio and sample metadata. Live playback depends on the host's opt-in audio and media settings.
- **User Properties → Add Property** creates labeled playback controls. Choose from the fields supported by the layer, including visibility, color, text, offsets, opacity, shape, blend, cropping, particle settings and spectrum controls. Adjust slider limits, reorder controls or remove them. Animated opacity multiplies the sampled opacity. **Test Controls** uses temporary values in the preview. **Reset All** and **Done** restore the defaults. Exports also include an animation speed control. The limit is 512 properties including speed.

## Edit HTML, CSS and JavaScript

1. Start with **Project → New Web Source Project** for the Afterglow example or use **Import Wallpaper Project…** for a local Web manifest or HTML file. You can also drop one HTML file on the visual Web canvas. Keep the page and its dependencies in a dedicated folder. Keira copies the folder tree, skipping hidden items, shortcuts ending in .lnk, thumbs.db and node_modules. Links and special files are rejected. The source snapshot is limited to 1 GiB and 20,000 entries.
2. Select a file in **Source**. HTML, CSS, JS, MJS, JSON, SVG, GLSL, fragment, vertex and plain text files can be edited as UTF-8 up to 2 MiB each, with 16 MiB of changed buffers in total. Other files remain bundled. The file list and **Assets** section show what will go into the export.
3. Choose **Run** (⌘R) only for code you trust. Keira uses its offline WebKit renderer with a private read root, mute enabled and no system audio or media access. **Live Reload** reruns the preview after edits. Use the Code, Split and Preview layouts, select an aspect ratio or frame rate, pause, restart or stop. The first reported script or resource error, rejected promise or string sent to `console.error` appears under the preview. WebKit sometimes withholds local script details. A malformed manifest leaves the previous preview in place.
4. **Properties…** creates or edits controls, labels, combo choices and groups. Under **Show When**, choose rules and match all or any. Existing custom conditions stay in place until you replace or clear them. Edit defaults and additional fields directly in `project.json`. Handle its key in `window.wallpaperPropertyListener.applyUserProperties` in your code. Check each key independently because later events can contain only changed values. The starter demonstrates color, slider and text controls. **Test Properties** sends temporary scalar values to the running page. Test file and directory selections in the library.
5. Set the title in `project.json`. Choose **Export & Add…** (⌘S) for a fresh folder. Keira removes the Workshop ID and can include a snapshot from the current preview when it has no test overrides. Original sources stay intact. You can reopen the exported manifest or edit its files in your preferred code editor.

Use **Project → Translate Property Labels…** to pick a Web control or one of its option labels. Enter the English fallback and translation, then apply. Existing shared keys update every label using that key. Untranslated text falls back to English. IDs and option values stay the same.

When files in an imported source folder change, Keira shows **Folder changed** without loading or running any outside edits. **Reload from Disk** checks the original folder again, keeps nonconflicting local edits and stops before executing changed code. Resolve conflicts before replacing a source. **Allow Safari Web Inspector** exposes only the active preview to Safari’s Develop menu. Inspection turns off when the preview is replaced, stopped or closed.

## Prepare a Workshop submission

Choose **Project → Prepare Workshop Submission…**. Review the title, description, tags and rating. Choose an all-ages cover or capture a Web preview. Keira center-crops the image to a 512 × 512 JPEG. For an update, enter your own Workshop item ID and change note. Keira never infers the destination from a downloaded wallpaper.

**Prepare…** creates a new folder with validated wallpaper content, a preview and a local Steam test configuration. The visual draft's editable source file stays out of the submission. Inspect every included asset and verify you have permission to redistribute it. The generated VDF uses local paths, sets new items to private and omits visibility on updates. [Valve describes SteamCMD configuration as a testing workflow](https://partner.steamgames.com/doc/features/workshop/implementation). Keira does not sign in to Steam, publish or update a listing. Use [Wallpaper Engine’s publishing workflow](https://docs.wallpaperengine.io/en/scene/first/publishing.html) for actual distribution.

## Sources and output

Use **Project → Import Wallpaper Project…** for a project you have permission to edit. Choose its local `project.json`. Packed Scenes use the layer editor described above. Image and video projects need media directly beside the manifest. Loose 2D scenes can import static text, directly referenced source images and model/material references backed by local PNG or JPEG files. The importer uses the orthographic canvas size and static layer data. It reports skipped layers before creating a draft. This is a partial conversion. Original projects stay unchanged.

Each visual draft export is a Web wallpaper with `project.json`, a self-contained offline `index.html`, a preview JPEG and an editable `Source.keira`. To revise an export, open its draft. The exported folder includes your source media and shaders. Share it only when you can redistribute those assets. Imported video is embedded in full and plays muted. Use browser-compatible MP4, such as H.264. The loop duration controls animation. Video playback loops at the clip's own duration.

The SwiftUI editor and standalone Web project use the same Canvas 2D and WebGL 2 player. The preview has a nonpersistent WebKit data store, denies external navigation and embeds media as data. It sends scene changes independently of the larger media payloads. Exports retain Keira's normal offline Web wallpaper restrictions. Opening a Web draft does not start the separate Scene renderer, run SceneScript or invoke Steam.

## Animating a packed Scene

Select a visual layer and choose **Animation → Property**. A diamond identifies an existing track. For a new track, click **Add Animation**. For example, choose **Position** and **X**, move to frame 30, click **Add Key** and enter an offset of 100. At 30 FPS, the layer moves 100 scene units to the right in one second. New position, rotation and scale keys are offsets from the layer's base transform. New opacity keys use values from 0 to 1.

Click a diamond or use the arrow buttons to select a key. **Move to Frame** changes its timing. **Into Key** controls how the preceding segment reaches the selected key. Linear moves at constant speed, Smooth eases at both ends, and Hold waits until the final frame. Imported custom Bézier tangents are preserved unless you change the curve. X and Y have independent keys. Choose Loop, Reverse at End, Once or Time of Day for playback.

Turn on **Preview Frame** to hold just the selected property at the frame under the slider. Other tracks continue playing. Turn it off to resume that animation. Saving retains the complete track. The inspector edits exported channel timelines with up to 4,096 keys across all axes per property. Scripted properties, linked timelines, event tracks and unrecognized animation formats stay intact.

Use **Scene Options → Combined Timeline…** to edit position, scale, rotation or opacity tracks from several unlocked layers on a shared frame range. Join tracks, set playback timing and scrub them together. Naming a key holds the previous value until that frame. A named cue is a timed change of value. It does not call a script. Unlink a channel to keep its keys with independent timing.

## Current limits

- A draft allows 64 layers, 240 transform keys per layer, 12 GPU layers, four video layers, 48 MiB of imported media, 80 megapixels of embedded stills and 100,000 triangles. Individual OBJ, FBX and GLB inputs are limited to 16 MiB. Images are converted to PNG or JPEG with orientation applied. The draft limit is 78 MiB.
- WebGL 2 is required for shaders, texture masks, puppet meshes and 3D geometry. The player caps render resolution at 16 megapixels. Display scaling fills the viewport and crops the edges when the aspect ratio differs.
- See the [authoring comparison](EDITOR_COMPARISON.md) for differences from Wallpaper Engine. For packed 2D Scenes, the editor reads the selected JSON inside the package and updates only the edited fields in a private copy. It preserves other package entries, including `.tex` textures. It requires a 2D projection, at most 2,048 objects, a Scene JSON up to 16 MiB, and a project tree up to 8 GiB and 20,000 entries without links. Custom native shaders, general particle graphs, native puppet rigs, reflection probes and full physics scenes remain unsupported. GLB skinning and puppet animation export as Web wallpapers. Use GLB for animated models. Model textures and morph targets are unsupported.
- The editor tests run with `swift test --filter 'Editor|PackedScene|ScenePackageExtractor'`. They cover draft validation, file containment, editing, scene conversion, model import and offline Web playback.
