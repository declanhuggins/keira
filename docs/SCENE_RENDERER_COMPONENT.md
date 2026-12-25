# Keira scene renderer

The app owns selection, policy, launch, fallback, preview and export. A separate
process draws scenes. Both providers use the existing executable name,
bundle identifier, protocol v1 marker and token-matched readiness receipt.
The app remains responsible for disabling playback until the user opts in.

## Build and compare

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug
KEIRA_RENDERER=mit ./script/build_and_run.sh --build-only --staged
```

Fresh checkouts use [KeiraRenderer](../KeiraRenderer/) with Swift 6, Core Image
and Metal. Scripted builds fetch a pinned [FreeType archive](../LICENSING.md#font-rendering)
once for font rendering. Set `KEIRA_SCENE_FONTS=coretext` for offline builds.
The Swift renderer requires no CMake, shader translation libraries or JIT entitlements. The helper runs outside the app
process and is not sandboxed. The signed app bundle is inspected by
[BundledSceneRendererTests](../script/Tests/BundledSceneRendererTests.sh).

During a live project switch, the Swift provider prepares one replacement
at a time on a short-lived worker with an 8 MiB stack. Decoding and drawing
the first frame can use as much stack as an initial load on the main thread.
The old project stays active until the replacement is ready. The
[provider integration test](../script/Tests/check_render_provider.py) checks
a rejected load followed by two round trips on the same preview surface.

Only developers with a separately maintained compatibility checkout can run
the prior implementation. Configure its absolute root with
`git config --local keira.compatibilityRoot /absolute/path/to/KeiraCompatibility`.
The root must contain the external build script, source and required notices.
This setting selects the external helper for ordinary local builds. CMake
3.25 or later is required for that workflow. Missing configured sources are an
error. Explicit `KEIRA_RENDERER=mit` overrides this preference. Release builds
always select the in-tree provider. See [licensing](../LICENSING.md).

## Coverage and limits

| Area | Implemented | Remaining verification or gaps |
| --- | --- | --- |
| Assets | Bounded loose files, PKGV0001–0024 containers, shared assets, compressed textures, rotated TEX atlases and reduced-resolution mip selection, GIF, APNG and animated WebP | Additional texture layouts, uncommon compression, arrays and codecs |
| Motion | Keyframes, time-of-day tracks, parent transforms, parallax, cubic path following, dynamic text, instanced sprites, child emitters, ropes, trails, pointer forces, cursor ropes, planar wind and audio-driven vortices | Real path serialization, 3D physics, child history and exact saturation with varying lifetimes |
| Materials | Image layers, masks, acyclic layer inputs, masked distortion, temporal blur, selected Workshop layouts, limited multi-pass fragment programs, numeric shader variants, texture dimensions, material defaults and framebuffer reads | Custom vertex programs, general macros and functions, arbitrary GLSL, complex render targets |
| Geometry | OBJ and inline triangles, selected MDLV surfaces, MDLS rigs, MDLA clips, skinned Puppet meshes, perspective, depth, lights, shadow projection, reflection and scattering controls, HDR tone mapping and bloom | Unseen model layouts, bone opacity semantics, exact deformation, physically based materials, hardware EDR and matching advanced light transport |
| Media | Local movie textures with a scene clock, bounded media streams, authored sound including local FLAC and system-decoded Ogg Vorbis, rate, mute, pause and resume | Codec coverage, seeking under pressure, spatial sound and script-triggered playback |
| Scripts | Opt-in [restricted interpreter and path controls](../KeiraRenderer/SCENESCRIPT.md), local functions, counted loops, vector math, project defaults and live overrides, timers, read-only layer lookup, text alignment and width, texture animation, 2D hover, audio inputs, bounded instrument panels and three built-in modules | General JavaScript, arbitrary imports, general cross-layer events, clicks outside instrument panels and [other missing APIs](SCENE_FEATURE_COVERAGE.md) |
| Display | Screen-paced animation, fixed render scales and adaptive scaling, dormant static scenes, preview, export and token-checked native IOSurface publication | Screen transitions, real Lock Screen attachment, sleep, HDR displays, quality settings across GPU families |
| Protocol | Live project changes, rollback on rejected loads, property and presentation controls, volume, optional asynchronous first-frame PNGs, pause, parent exit and control-pipe EOF | Real project switching under pressure and cold-start measurements |

The host supplies overrides on top of scalar defaults in the project's
`general.properties`. Clearing overrides restores those defaults. Ordinary
2D SDR scenes and batches made entirely of the supported stock SDR programs
use encoded sRGB blending. Generic model lighting and HDR scenes use linear
color. Standard bloom measures the brightest channel in display space,
with a default threshold of 0.65 and strength of 2. The glow uses quarter-size
buffers and keeps the highlight color. HDR uses its own linear pyramid and
tone mapping.

Plain TEX layers and supported scrolling layers honor nearest sampling
independently of wrapping. The scroll effect applies signed quadratic speed
in layer widths before repetition. Unpadded model color and normal maps can
tile independently. Padded textures and sprite atlases stay isolated.
Fit previews preserve transparent margins. Desktop windows keep a black
backing.

Composition layers with background copying disabled start transparent.
Audio bars draw in their own transformed rectangle so downstream scrolling
and lens effects stay local. Fixed bar layouts support four edges, two
radial directions, centered and stereo axes, and source-alpha intersection.
Peak reduction precedes fractional frequency binning. The Workshop solar
flare projects the light in texture-height units with independent sun and
ghost flags. Noise and internal reflections remain approximations.
Precise blur reads the vertical pass's third
texture as coverage after both axes. Two-channel flow and shake maps use
the two stored components, including the component stored as alpha.
Puppet attachments inherit visibility independently of the rig's own paint
opacity. Procedural light quads without an explicit size use the projection.

[Light shafts](https://docs.wallpaperengine.io/en/scene/effects/effect/lightshafts.html)
follow the authored quadrilateral. Radial shafts leave a clear center and
can cross zero turns. Corner and linear modes follow different paths through
the noise field. God rays use a luminance gate and a directional or
radial caster. Shine retains source coverage. Exposure and falloff approximate
the desktop appearance. The exact ray phases and gradient maps can differ.

[Blur](https://docs.wallpaperengine.io/en/scene/effects/effect/blur.html)
uses two alternating reduced textures. Its final pass applies tint, alpha,
mask and the requested normal, blend, under or cutout mode. Project layers
use their authored pixel footprint while fullscreen layers use the output.
Orthographic zoom and cursor depth are evaluated separately. Two-dimensional
image meshes honor explicit depth-test and write settings. Metallic image
reflections retain the surface tint, and the strength of a reflection is
independent of its mask coverage.

System font aliases use the same 300 dpi point conversion as packaged fonts.
Missing Consolas, Comic Sans MS, Cambria and Arial faces fall back to Menlo,
Chalkboard SE, Georgia and Helvetica respectively.

Desktop playback and compatible BGRA IOSurfaces on Apple GPUs allow two
outstanding presents and skip a tick when both are busy. Pause, synchronous
updates, project replacement and exit drain outstanding work. The first
frame, snapshots, adaptive timing and other IOSurfaces use synchronous
presentation. Static scenes stop the clock until an input changes.

Surface filters, meshes, particles and presentation share a serial Metal
queue. A command buffer groups up to eight operations and is submitted
early at four megapixels of new allocations. CPU reads and renderers on
other queues wait for completion. A caller that passes the composition's
queue as `consumingQueue` must submit all reads there before requesting
another frame. Omit this argument to retain a frame independently.

The provider opts into smaller working surfaces when a draw exceeds the
pixel budget for framebuffers, effect textures, projected mesh samples
or particle fill. Source texture and simulation limits stay fixed. Keira
reuses the same script tick, pointer and logical screen size and retries
on a fresh command scope.
It stops at the 960 × 540 preview area or below and remembers a successful
size for that display and framing until a property edit or resize. The
presentation pass scales the actual image extent to the requested viewport.
This can reduce detail even at a fixed quality setting. Direct composition
calls still require the exact requested size by default. Other resource
failures propagate without a retry.

For fused effects, Keira reduces the resolution of coverage and direction
maps if they would crowd out the source and destination.
The full texture budget still applies to every allocation and cache hit.

Decoded source and mask uploads each have a limit of 64 MiB and 128 entries.
The renderer also retains up to 48 MiB of artwork and caption textures
and reuses up to 64 MiB of private scratch on the ordered presentation path.
The caches exclude animated source images, video and framebuffer reads.
A moving camera can reuse local artwork and mipmaps. Text replacements
invalidate cached glyph textures. Color, scale and filtering changes cannot
reuse stale placements. The compositor can resolve small overlays separately
within a shared one-megapixel allowance per frame.
Reduced-resolution 2D puppets use the chosen scale for intermediate filters.
Unlit image puppets retain the surrounding SDR blending space. Multi-pass
composition blur scales with the viewport. An SDR canvas can run two
separable Metal passes for a Gaussian blur up to sigma 4. The red mask
applies to the final result. Eligible mesh batches restrict
their render targets to the visible bounds. Animated puppets share their
validated triangle indices and upload only distinct skinned vertices. A
16 MiB pose buffer cache waits for GPU completion before reusing a slot.

Apple GPUs can blend fitted SDR layers in one render pass. Unchanged
attachments can continue through compatible sprite passes, unlit 2D
puppets and SDR bloom. Reflective image puppets still shade in linear
color. Separate conversion passes preserve the surrounding SDR canvas.
The ordered consumer can use a direct full-frame copy or Lanczos upscale to
BGRA. A crop, host color adjustment or incompatible surface retains the
ordinary presentation path. Core Image remains in use for decoding,
unsupported graph operations, mixed layers, snapshots and HDR processing.
The displayed frame rate also depends on the screen and host frame cap.
An offscreen surface update measures throughput, not actual monitor refresh.

The Swift renderer runs a restricted graph of operations for supported fragment
programs. It never passes wallpaper text to a native compiler. Each fragment
or vertex input is limited to 32 KiB before reading. Three recognized header
names select built-in arithmetic, texture dimensions and blending operations.
They never open files or expand source. An omitted boolean option can resolve
to false when another material declares it for the same shader in the same
scene. Unresolved names still reject the scene.

For a nonstandard texture coordinate name, a companion vertex file can
declare a fixed layout with a standard model-view-projection transform and
direct copies or rearrangements of the first texture coordinates. The reader
accepts at most 256 tokens and eight outputs. Additional transforms, uniforms,
vertex programs and general shader functions remain unsupported.

### Stock materials and cameras

Keira recognizes 19 mesh shader pairs across three groups. The
lookup uses SHA-256 over the two local files with a zero byte between them.
Each stage is limited to 32 KiB. The selected Metal code is part of Keira.
Changing either file prevents that match. Unrecognized layouts must pass the
ordinary restricted interpreter or the renderer reports them as unsupported.

| Stock scenes | Fixed material behavior |
| --- | --- |
| Fantastic Car and Ricepod | Packed paint and normal channels, glass after opaque submeshes, a reflected floor, hull lighting, engine glow and orbital layers |
| Demon Core and DNA Fragment | Audio-driven displacement, sky and background color controls, helix and ribbon motion |
| Neon Sunset and Retro | Moving terrain, striped sun, cloud horizon, tiled patterns and decals. A separate fixed effect reads the grain texture. |

Razer Vortex uses a separate, fingerprinted color effect that samples the
project's tint ramp with radial, spatial or time-based coordinates. Generic
lit world meshes decode packed normal slopes and use the light map to mask
direct lighting. Models without scene lights retain their baked lighting.

Shimmering Particles uses a separate, fingerprinted sprite material. Its
red-channel mask, depth-dependent softness and two-color palette run in
the instanced particle pass. Both styles use the project's color controls
and draw at half the generic particle diameter. Other particle materials keep their existing
size conventions. Generic particle passes can also map a project property
to `tint` when no explicit `color` is present.

The reflection pass runs once per eligible batch, uses only objects marked
`reflected` and caps the longest side at 1024 pixels. Disabling reflections
skips that pass. Immutable packed maps reuse GPU uploads within a graph,
up to 128 entries and 16,777,216 source pixels plus mip levels.

For root-level 3D models without an orthographic canvas, the eye, center
and up vector define a world-space camera. The renderer supports up to
eight camera paths, 64 shots and 512 keys. One key holds for the whole shot.
Two keys use a cubic curve with duplicated endpoints. Longer sequences
interpolate linearly between keys. Shots cut at the next boundary. An omitted vertical
field of view defaults to 50 degrees. Explicit values take precedence.
Camera-facing particles project their positions, sizes and trail directions
with the same view. They composite in layer order and do not share mesh
depth. The supported fullscreen sky and framebuffer layers may accompany
this camera. Other mixed image scenes, skinned models and explicit
orthographic projects keep their scene-space projection.

Opening a project, producing a nonuniform image and changing pixels over
time are playback checks. Exact lighting, particle occlusion, camera framing
and animation phase require [comparisons with matched desktop frames](SCENE_AB_TESTING.md#compare-stock-scenes-with-windows).

### Compositing

Two-pass precise blur uses a fixed, separable Gaussian on Metal. Each pass
sets the sample spacing along its own axis in original artwork pixels.
A reduced intermediate scales the spacing on each axis before sampling.
The second pass combines the
result with the original using the painted mask. Nonintegral or oversized
inputs use an approximate Core Image blur. The five- and seven-pass Workshop
bokeh layouts use different effective radii, both approximations.

In exported 2D scenes the camera preserves signed mouse influence through
±4. Long delays use an estimated settling time. Cursor ripple projects the
pointer into the local image and propagates wakes on a 60 Hz Metal grid
with at most eight steps per frame. Motion sweeps a stroke between samples.
A press can also create a wake without movement. Four directional channels
carry the wave and painted obstacles can reflect it. Exact desktop damping
and four-corner projection for cursor ripples remain incomplete. Transparent solid layers
can serve as pivots while ancestor fades and visibility still apply.
Unkeyed bones on a sparse puppet track retain the underlying pose.

The fisheye pass maps normalized radial distance back to a hemisphere
angle. Its center and size use the layer UV coordinates even for rectangular
targets. The pass preserves the center and pixels outside the disk. Text
alignment distinguishes the top, middle and bottom baselines of the caption
block. Packaged fixed-pitch Latin labels use integral character advances
before wrapping. Complex scripts retain Core Text shaping.

The image and text compositors support 32 numbered layer blend modes.
They apply color operations to unassociated RGB, then combine coverage in
premultiplied form. The fluid solver supports a single emitter with static
inputs, a grid of up to 256 × 256, nine pressure iterations per fixed 30 Hz
step and at most eight warmup or catch-up steps per draw. The fixed fluid
layout accepts 18 validated records. Other effects keep their existing limits.
The solver, noise remapping, lighting, particle timing and camera interpolation
can differ from the authored preview.

[Water caustics](https://docs.wallpaperengine.io/en/scene/effects/effect/watercaustics.html)
read cell, random, displacement and diffuse fields from slots 2–5 or
from the user's shared assets. Six channels pack into two textures.
Projection, color variation, blur, glow, dispersion and blend modes use
a fixed Metal pass. A local cellular approximation covers missing defaults.
No Wallpaper Engine maps or shader programs ship with the renderer.

### Scene quality and texture sampling

Render resolution sets the output grid independently of the following controls.
The host sends these settings when it starts the MIT provider.

- **Scene quality** (`KEIRA_SCENE_QUALITY`) sets an upper bound on the source
  detail retained for a displaced lookup. Low, Medium, High and Ultra retain
  up to 1.25, 2, 4.5 and 8 source texels per output pixel on each axis.
  High is the default. Small assets and layers without these effects can look
  identical across presets. Eligible axis-aligned motion layers sample the
  source at the final pixel centers, including the fractional camera offset.
  This avoids interpolating the warped layer a second time. Rotations, shared
  images and compound filters keep their existing placement paths.
- **Texture resolution** (`KEIRA_SCENE_TEXTURE_MAX_DIMENSION`) requests a
  longest side of 2,048, 4,096, 8,192 or 16,384 pixels. Static textures use
  suitable authored mip levels when available. Single-level artwork can be
  reduced at load time with its logical size preserved. Volume lookup tables
  and atlases whose smallest frame would disappear retain their grid.
  Memory and package limits still apply.
- **Anti-aliasing** (`KEIRA_SCENE_MSAA`) requests 1, 2, 4 or 8 samples for
  mesh edges. The main mesh pass resolves to one texture before compositing.
  Flat 2D artwork and reflection targets stay single-sampled. Unsupported
  counts fall back to a lower count. Oversized attachments or allocation
  failures use the ordinary single-sample pass.

All source uploads and mip reductions share the per-frame sampling allowance.
A displaced layer can use up to half of the allowance or a twofold input
grid on each axis, whichever is larger. The shared budget still limits this
allocation and reserves capacity for later mip reductions. Some multi-pass
distortions can spend up to four million additional samples from the same
allowance to reduce repeated interpolation.

### Water effects

Water ripples accept either sampler order when the built-in normal map is
identified. Two normal samples move in opposite directions over a common
drift. The effect supports the legacy scale property, perspective and an
optional specular highlight. Without a normal map Keira estimates the wave.
Water flow alternates between two displaced samples with adjustable feather.
A phase texture can mix in another pair offset by a quarter cycle.

VHS uses a separate
noise texture and mask, with correlated midtone noise in both single and
combined passes. Its exact tracking artifacts and noise pattern can differ.

The host supplies the opt-in spectrum using the existing Core Audio monitor.
Only frequency amplitudes cross the pipe. The helper has no system capture,
microphone or JIT entitlement. Its global IOSurface identifiers retain the
existing protocol's local visibility limitation. A private transfer mechanism
is still desirable.

## Windowless scene checks

The fixed-size MIT helper runs its IPC, timers and IOSurface output on a Core
Foundation run loop without creating an NSApplication. Desktop presentation
remains separate. The standalone checker links only the scene input and
drawing targets. It creates no windows, never starts the audio engine, and
does not run SceneScript. It uses the same saved-value fallback and instanced
particles as the MIT helper. Missing script values use field defaults.

Use a private, read-only copy containing `assets/` and `group/id/project.json`.
Pass 1–100 explicit scene keys per process. Group names use ASCII letters,
numbers and hyphens. IDs may also use underscores. Keep raw frames and reports
outside source control. For example, with an existing fixture named `sample`
in a group named `fixtures`, run these commands from the repository root.

```sh
swift build --package-path KeiraRenderer -c release --product KeiraSceneCheck
probe="$(swift build --package-path KeiraRenderer -c release --show-bin-path)/KeiraSceneCheck"
python3 script/Tests/check_scene_probe.py "$probe"
frames="$(mktemp -d)"
"$probe" --snapshot /path/to/private/copy --frames "$frames" fixtures/sample
```

Each JSON line reports either a rejection reason or a 640 × 360 sample at
time zero. The optional frame directory must already exist outside the copy.
The checker writes new top-down BGRA8 files there. Omit `--frames` for JSON
alone. `ms` includes loading and first-frame readback. `black` checks the
first sample's RGB values. `moving` compares all bytes with a second sample
at 0.6 seconds for scenes classified as dynamic. A constant sample pair
cannot establish that a scene is static. Dynamic scenes that start black
receive additional samples at 3 and 10 seconds if needed. The optional
`firstNonblackSample` is the first sampled time with any nonzero RGB value.
It leaves the original `black` and `moving` measurements intact.
`disabled` counts saved script
bindings. These probes do not measure sustained playback or visual accuracy.

2D particle systems can opt into depth projection and near-camera fading
independently of a 3D camera. Emitters use separate deterministic streams
for repeated instances of a preset. The lowest authored identifier keeps
the original phase. Selectable scenes always isolate streams so toggling
a sibling cannot change the surviving emitter. Exported sprites use
clockwise radian rotation, including presets without emitter IDs.
Trail orientation follows velocity. Two-axis
position oscillation offsets Y by a quarter turn. An animated opacity
and explicit color picker can replace a random spawn tint without
changing subsequent random samples. Continuous emitters with a fixed playback
rate sample the instance opacity timeline when each particle is born.
Prewarmed particles use frame zero. Bursts, live controls and scripted
rates retain current opacity. Random lifetimes may need an extra pool of
earlier births. These births spend
the same frame allowance. Velocity alignment does not change atlas age.

For a standalone scalar turbulent launch, sprites and sprite trails scale
initial speed by 1.8 seconds divided by the mean authored lifetime, with
a 0.5-second minimum divisor. This approximates the travel measured in
isolated emitter tests. Instance lifetime changes how long particles last.
Explicit forward vectors, nonzero angle offsets and additional initial
velocities keep the authored speed. The turbulence field and random
placement of individual fog sprites can still differ between players.

Particle draws submit up to 4,096 instances at a time. The shared per-frame
limits are 65,536 simulated births, 2,097,152 simulation operations, 256
draw runs and 134,217,728 pixels of sprite coverage. Animated emission
uses sampled timing. Upright single-page sprite sheets select cells per
particle, using seeded random selection or a lifetime-relative sequence.
Animated cells of equal size blend at fractional frame times unless the
asset disables [frame blending](https://docs.wallpaperengine.io/en/scene/particles/component/general.html).
Random frame selection stays discrete.
Rope trails sample each particle's trajectory in seconds and map one
texture across the path. Neighboring sections share their edges. The
viewport scales trail width independently of the emitter transform.
The Metal pass prefilters small immutable sprites up to 2,048 pixels on
each axis. Atlas filtering stops at the coarsest level with all frame
edges aligned to whole texels. Both samples in an animated transition
stay inside their own cells. All retained levels count toward the cache
budget.

World-space 2D emitters rotate the launch with the layer while gravity
stays in scene coordinates. Exported box emitters with omitted bounds
use a finite default volume. Explicit zero bounds still emit at a point.
A turbulent velocity initializer with both speed bounds omitted uses
100–250 scene units per second. Random seeds and warm-up phase can differ
from the desktop player.

Adjacent compatible sprite systems preserve draw order on one attachment.
Refraction, canvas reads and mesh batches separate those draws.
Effects can fuse up to eight compatible operations
per GPU dispatch. A page holds up to 32 retained passes. For consecutive unconditional
Metal passes the output of the first can be released when the second
finishes. Both still count against the pixel budget. A dense scene can
finish one page into a half-float canvas and continue with one more page.
The split cannot break a mesh depth batch. Both pages account for retained
layer inputs, and the checkpoint counts against the same 50,331,648-pixel
framebuffer budget. Hidden layers still count if an effect samples them.

The texture decoder can select smaller authored mips or downsample
large assets to stay within its budget. Particle history and some models,
material layouts and effect kernels use approximations. Start-silent sound
layers stay silent without an explicit play event. Instrument panels can
start or stop named sound layers. Single and loop playback restart from
the beginning, while active random playback keeps its current schedule. Oversized media, unknown
effects and unsupported shaders can still reject a project.

## Repeatable cross-provider comparison

For routine regression tests with a prior complete report, use its first
provider’s SHA-256 digests. This launches only the windowless MIT helper.
An unequal digest flags the case but cannot give a pixel error magnitude.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh build --configuration Release
python3 script/Tests/compare_renderer_frames.py \
  --recorded-reference /path/to/previous-comparison.json \
  --candidate .build/keira-renderer/Release/output/KeiraSceneRenderer.app \
  --report "dist/renderer-comparison-$(date +%s).json"
```

The following fresh-capture command launches the external provider as well.
Some external builds can activate the foreground app during startup. Use the
recorded workflow while the Mac is in use.

Run from the main repository with the external compatibility checkout configured.
Each process receives a temporary project, synthetic shared shaders, a packed
texture and its own preview surface. Capture, SceneScript, sound output and
native wallpaper publication are disabled. The test compares all BGRA bytes in
22 pairs of 640 × 360 frames across 21 cases and fails on missing, skipped
or mismatched output.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh build --configuration Release
KEIRA_RENDERER=compatibility ./script/build_scene_renderer.sh build --configuration Release
reference="$(git config --local --get keira.compatibilityRoot)"
mkdir -p dist
python3 script/Tests/compare_renderer_frames.py \
  --reference "$reference/.build/scene-renderer-standalone/Release/output/KEIRASceneRenderer.app" \
  --candidate .build/keira-renderer/Release/output/KeiraSceneRenderer.app \
  --report "dist/renderer-comparison-$(date +%s).json"
```

The cases cover color, orientation, placement, rotation, scaling, clipping,
parent transforms, alpha, property defaults and overrides, framing, aspect
ratios, repeating and clamped edges, gradients and channel permutation.
A time-driven shader must reach both authored endpoints. Its two captures
share one digest. The JSON records both executable hashes, captured frame
counts, output hashes and error counts. These checks do not measure pacing,
intermediate animation frames, real project coverage or battery use.
For timed captures of authorized projects, see [Scene A/B testing](SCENE_AB_TESTING.md).

## Acceptance before switching

1. Run the renderer tests above and `./script/codex_check.sh --full`. The synthetic
   [protocol check](../script/Tests/check_render_provider.py) compares real GPU pixels
   before and after a live property update, validates the PNG dimensions, then
   checks exit and rejection of an application manifest.
2. Compare both providers against identical, authorized projects and Windows
   captures. Include scripted scenes, model materials, particles, animated
   textures, aspect ratios, input and audio. Record unsupported features and
   visible regressions per scene. Align frame times, scale and display settings.
3. Check warm and cold switching, per-display preview, export, native surfaces,
   sleep/wake, battery and sustained CPU/GPU and memory use on both Macs.
   Keep measurements and any private content out of source control.
4. Keep the existing local selection until those checks and visual review pass.
   To switch deliberately after acceptance, unset the local configuration
   and explicitly select `KEIRA_RENDERER=mit` for the first live update.
   Use the normal safe updater to return to a configured compatibility build.
