# Scene renderer A/B testing

Scene compatibility reports are most useful when the Windows reference and
Keira run the same authored state at the same output size. A matching timestamp
alone is not sufficient: particle emitters, randomized start states, and video
textures can start at different phases.

## Capture the in-tree Swift renderer

Build the helper first, then choose an authorized, local project folder
and a fresh output directory. The candidate path uses an offscreen preview
without changing the desktop or publishing to the wallpaper extension.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug
python3 script/export_scene_render.py --candidate --project "$PROJECT" \
  --runtime .build/keira-renderer/Debug/output/KeiraSceneRenderer.app \
  --width 1920 --height 1080 --output "$OUTPUT"
```

For projects that need local shared assets, supply `--assets "$ASSETS"`.
Match the size and timeline of the reference captures. Record rejected
scenes as unsupported. Native-session diagnostics require the external
compatibility provider and are unavailable in candidate mode.

## Compare stock scenes with Windows

Use a local copy of Wallpaper Engine's `projects/defaultprojects` directory
as `$SCENES` and its shared assets as `$ASSETS`. Set `$RUN` to a private
directory outside the website. The Windows SSH host needs Wallpaper Engine
running in its signed-in console session. The Mac needs Metal, Xcode and
Python with Pillow and NumPy.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh build --configuration Release
python3 script/capture_comparison_windows.py --host desktop --stock --output "$RUN/windows"
python3 script/score_stock_scenes.py --windows "$RUN/windows" --scenes "$SCENES" \
  --assets "$ASSETS" --output "$RUN/scores"
```

Both commands default to all 14 stock scenes. Append the same space-separated
folder names to each command to select a subset. Stock capture opens temporary
1280 × 720 windows for three seconds at a target 30 fps. It leaves the user's
Windows properties intact. Add `--resume` to the capture command to retry an
interrupted run. For before and after comparisons reuse the Windows directory
and pass a separate `--build-root` and fresh `--output` to the scorer for each
Release build.

The scorer checks SHA-256 for the project and scene JSON. Check the rest of
the asset versions separately. Keira runs the package defaults offscreen with
scripts and audio disabled. It renders every preceding frame, then pairs each
Windows sample with the closest 30 fps frame using the recorded delay since
window detection plus the sample timestamp. No image-based offset is fitted.
The clocks and random seeds remain independent.

Each scene's `result.json` includes the mean absolute error per RGB channel
on a 0–255 scale and the fraction of pixels within 10 levels on all three
channels. Each row records the capture file, elapsed seconds, Keira frame
index, both metrics, then the Windows and Keira changes from the previous
sample. Average the scene means equally to avoid overweighting windows with
more captured frames. JPEG compression, startup fades, scripts, settings and
animation phase can affect both metrics. Inspect the frames as well.

## Build a private comparison gallery

On the Mac, use Python 3.11 or newer, Xcode Command Line Tools, Node.js,
`ffmpeg` (including `ffprobe`), and `cwebp`. Install the website dependencies
in a separate checkout of the website with `npm ci`. Pass its path with
`--website` when requesting a preview. The Windows
desktop must have Wallpaper Engine open in its signed-in console session. Use a
working SSH alias for that desktop, and
install the same Workshop project versions on both machines.

Keep an ordered JSON catalog in a private directory. The required fields are
the Workshop `id`, the `title`, the credited `author`, and image `alt` text.
Optional fields include `description`, `artworkName`, `artworkURL`, and
`artworkCreditLabel`.

```sh
python3 script/compare_workshop_scenes.py \
  --catalog /path/to/private/catalog.json \
  --output /path/to/private/new-capture-run \
  --website /path/to/website \
  --preview /path/to/private/preview \
  --host desktop \
  --runtime /Applications/Keira.app
```

The runner captures both engines at 1280 × 720 and 30 fps. Windows opens
temporary Wallpaper Engine preview windows. Keira captures an isolated native
Scene provider. Packing verifies matching Workshop inputs, normalizes the
capture timing, and estimates one constant frame offset from several motion
windows. When the evidence is weak, the packer retains the original timing.
Each pair uses one video track at the original playback speed. Independent
particles, clocks, scripts, and randomized effects may still differ. Keira
captures run silently. Pass `--scene-script` to the runner or directly to
`script/capture_comparison_mac.py` to opt into executing the selected scenes'
scripts. The capture manifest records that choice and `--resume` requires it
to match. This option is independent of Keira's desktop settings.

Use a fresh output directory after an engine update. `--resume` retries an
existing run. `--reuse-captures` repacks saved originals, and `--stage-only`
rebuilds the private preview from verified packed files. Per-project manifests
record the input hashes, renderer versions, capture timing, and selected offset.
The private viewer in `script/scene_comparison/` builds independently of the
public homepage. Serve the preview on loopback to keep the selected Workshop
artwork local.

```sh
python3 -m http.server 4188 --bind 127.0.0.1 --directory /path/to/private/preview/out
```

Select a thumbnail, then drag the divider or use the arrow keys to compare
Keira on the left with Wallpaper Engine on the right. Pause the clip to
inspect a single matched frame. Home and End reveal each full frame.

## Smallest useful report

For an ordinary discrepancy, provide:

1. the Steam Workshop ID;
2. one 10-15 second Windows capture and one 10-15 second Keira capture;
3. lossless PNG stills from both captures at the clearest discrepant moment;
4. the capture manifest below; and
5. a short time-coded description, for example, `00:04-00:08: sky bends with
   foreground grass; upper-left rectangle should be transparent`.

Keep the clips at their original pixel dimensions. Do not crop, rescale, add
HDR tone mapping, or send a recompressed social-media copy. PNG image sequences
or a lossless video codec are ideal; a high-bitrate screen recording is still
useful when those are impractical.

## Capture contract

Use the following settings on both renderers whenever possible:

- the same viewport size and aspect ratio, preferably the Scene's authored
  resolution or a fixed 1920 x 1080 diagnostic window;
- 100% display scaling for a diagnostic window;
- 60 FPS, playback rate 1.0, and the same quality preset;
- default wallpaper properties, followed by a cold reload;
- audio response disabled or the same saved audio input on both machines;
- a stationary pointer in the same location and no mouse interaction;
- SDR/sRGB output with HDR, Night Shift, and display color enhancements off;
- the same crop mode, alignment, flip, and color settings.

Start each recording shortly after a cold load and record at least 10 seconds.
For animated comparisons, align the clips by a distinctive authored event
(such as a meteor crossing or pulse peak), rather than comparing frame number
zero on each renderer.

## Manifest template

Copy this next to the captures as `manifest.txt`:

```text
Workshop ID:
Wallpaper title:
Windows Wallpaper Engine version:
Keira version/commit:
Scene provider version/commit:
Windows capture pixel size:
Keira capture pixel size:
Display scale on each machine:
FPS and quality preset:
Crop/alignment settings:
HDR/SDR and color profile:
Wallpaper property values (or "defaults"):
Audio response/input:
Pointer position and interaction:
Cold-load or resumed:
Discrepancy timestamps and screen regions:
Expected behavior:
Observed Keira behavior:
```

Name files consistently, for example:

```text
windows-2064316482-1920x1080-full-0001.png
keira-2064316482-1920x1080-full-0001.png
```

## High-signal isolation pass

If the full Scene is ambiguous and the project is editable, duplicate it in
Wallpaper Engine and capture this ladder without changing transforms:

1. source layer with all effects disabled;
2. each suspect layer by itself;
3. the layer after effect 1, then after effects 1-2, continuing in serialized
   order;
4. the effect's **Show Mask** view when Wallpaper Engine exposes one;
5. the cumulative composition and the final Scene.

Capture the same ladder in Keira diagnostics. For a mask discrepancy, include
the decoded mask dimensions and a grayscale mask image. For alpha/compositing
issues, render the isolated layer over black, white, and mid-gray backgrounds;
this quickly distinguishes bad alpha, premultiplication, and layer-order
behavior.

Do not send the entire Workshop package unless specifically requested. The
Workshop ID is normally enough to locate an already subscribed project, while
the paired captures and manifest identify which state should be reproduced.

## Root placement and camera shake checks

Use a single off-center marker with no effects, parallax, or animation to
verify root placement. At a 1280 × 720 output, a 120 × 120 marker centered at
(1920, 1620) on a 3840 × 2160 authored canvas should cover 40 × 40 pixels around
screen position (640, 180). The Windows reference placed it there with the
Scene version omitted and with versions 0, 1, 3, and 4. A marker at the center
of the canvas cannot detect a flipped vertical origin.

For a redraw check, put the marker at the canvas center and make camera shake
the only animation. At amplitude 0.5 and speed 1, its measured position should
vary across consecutive samples for both roughness 0 and 1. Leave
`SCENE_CONTENT_QUIET_FORCE_DYNAMIC` unset when checking this regression.

## Water displacement and bloom

For a water effect that appears slower or weaker, compare the UV displacement
at fixed shader times before measuring playback rate. A repeating normal map
can look correct near the first tile and become nearly stationary when its
coordinates cross the tile boundary. Check the sampler against the packaged
`.tex` flags, even when the project has no texture metadata sidecar.

For excess brightness in a bloom stack, compare a small region with bloom
enabled and disabled. Check the provider log for a shader passthrough fallback
and inspect the extraction pass before tuning thresholds or intensity. For a
video source, freeze the input frame across both engines. If the extracted
highlights agree but the blur spreads differently, read back `g_TexelSize`
from both a full-size and a downsampled pass. On a 1280 × 720 output, both
should receive (1 / 1280, 1 / 720), including when the authored canvas is
3840 × 2160.

## Clock formats and particle defaults

For an authored clock with multiple formats, freeze the time on both engines
and select each option, including the hidden state. Check the rendered text
with SceneScript enabled and compare the native fallback with it disabled.

For a missing SpriteTrail, compare a moving emitter with `length` omitted
against the same emitter with `length: 0`. Windows supplies 0.05 for the
omitted field and keeps the explicit zero. A positive diagnostic `minlength`
keeps the control quad visible when reading the uniform in either case.
If the trail renders but the glass distortion differs, read back
`g_RefractAmount`. The generic particle shader uses 0.05 when the material
omits it and keeps an authored override.

## What Keira should compare

A renderer investigation should retain these outputs per suspect pass:

- raw source texture and decoded alpha;
- decoded paint mask and its physical versus mapped resolution;
- texture/sampler slot bindings and shader combos;
- layer transform, crop rectangle, origin convention, and parent transform;
- pre-effect, post-effect, and post-composite frames;
- an absolute-difference heatmap and motion-only difference across nearby
  frames.

That evidence separates asset decoding, transforms, effect masks, shader math,
alpha blending, and final scaling instead of treating every mismatch as a
single final-frame problem.

## Representative regression scenes

These IDs identify historical reports. Confirm that Windows and Keira have
the same project revision before reproducing one. Use a small synthetic test
for the renderer rule during development and save the matched scene captures
for visual checkpoints.

| Workshop ID | Historical symptom | Renderer rule to verify |
| --- | --- | --- |
| `2064316482` | Water Waves moved the sky and a black patch appeared in the top-left corner. | Bind the authored mask slot and use the legacy origin for versionless Scenes. Grass and the character can sway while unaffected sky regions stay still. |
| `1704469491` | The highlights on moving water rendered black. | Shine's copy-background pass reads the intended composite before it blends the highlight. |
| `3381829256` | The dog's eye lost its shape during the blink. | Keep Puppet deformation and transparent overlay composition correct across the full blink cycle. |
| `2836396852` | The spritesheet displayed the wrong region while animating. | Keep UV coordinates relative to the authored frame and preserve the frame rectangle through offscreen passes. |
| `2081009591` | Moving the cursor down reversed the Scene's expected vertical parallax. | Convert pointer coordinates into the authored Scene convention consistently. |
