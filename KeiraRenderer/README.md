# Keira scene renderer

This Swift 6 package targets macOS 14 and later. It is distributed under the
[Keira MIT license](../LICENSE) and uses the local [shared filter package](../Sources/Package.swift). It has no third-party Swift package dependencies.

The [renderer build script](../script/build_scene_renderer.sh) also builds
[FreeType](../LICENSING.md#font-rendering) for hinted scene labels. The
first build fetches a pinned source archive and verifies its SHA-256.
Build products and the download stay in `.build/scene-fonts`. For an offline
build without the cache, set `KEIRA_SCENE_FONTS=coretext`. Direct SwiftPM
builds use Core Text. Run the scripted renderer tests to exercise both the
hinted rasterizer and its fallback.

- [SceneInput](Sources/SceneInput/) validates and reads projects, packages, local assets and textures.
- [SceneDrawing](Sources/SceneDrawing/) evaluates layers at a specific time and composes Metal and Core Image passes on one queue.
- [KeiraSceneProvider](Sources/KeiraSceneProvider/) presents frames with Metal and implements Keira's host protocol. Fixed-size previews and exports run without an NSApplication.
- [KeiraSceneCheck](Sources/KeiraSceneCheck/) samples explicit scene copies without starting a GUI. See [windowless scene checks](../docs/SCENE_RENDERER_COMPONENT.md#windowless-scene-checks).

Scene option links compare literal values during initial loading and live
edits. File-based text layers use private Core Text fonts from `fonts/`
in the archive, project or shared asset root. Only local TTF and OTF files
are accepted. The direct font reader allows 8 MiB per file. Horizontal labels
with up to 256 distinct printable ASCII or basic CJK characters can
also use a larger local TrueType file. For eligible fonts the renderer reads
only the necessary tables and glyphs and builds a private subset. Reads share
the 8 MiB allowance across label changes. A scripted label starts with its
saved text and grows the subset when new characters appear. The character
limit applies to the union of characters used by that label. Layout-dependent scripts, missing
glyphs, unsupported outlines and restricted fonts reject this route. The
font cache is limited to 16 MiB per scene. The renderer never registers
these fonts system-wide. Text edits recompute
glyph bounds. Simple single-line labels use integral scene-pixel advances
with kerning. Complex scripts keep Core Text layout. A missing Latin character can use a system glyph on the primary baseline.
A missing glyph and any following spaces share the substitute font. The
hinted path uses the system font when available and falls back to Core
Text if access is unavailable. Outlines can differ from Windows.

The built-in scrolling `genericimage`, masked `swayimage`, and two- and
four-texture `flowimage` layouts use a fixed Metal kernel. Scrolling tiles
the image. Flow crossfades between displaced samples and clamps at the
edges. Four-texture flow reads the first texture as a direction map and
composites three independently timed color layers in order. The kernel
accepts validated texture slots and numeric controls only.

For an always-visible surface warp on an unmodified static layer, the
renderer can sample the original art at displaced coordinates in one
pass. This applies down to one quarter of the source dimensions, within
the shared per-frame sampling budget. Shake maps encode signed motion in
red and green. Subsequent maps can control time offset and opacity.
Ordinary image layers keep mip filtering when scaled down.

At High and Ultra quality, warped image puppets and illuminated planes
can retain a finer grid through the final mesh projection. For orthographic
puppets starting with a displacement and small image planes with a shake
effect, the renderer can warp the original grid and sample it once at
placement. Both axes must retain at least half the original resolution.
Extra upload and pass pixels count against the shared sampling allowance.
Multi-pass puppets fitted to a smaller grid avoid a second mip reduction.
Small screen-space color blends can run on their clipped overlap so a group
of labels or controls does not force the entire scene to a lower
resolution. The frame and texture budgets still apply.

For moving image planes, Keira caches a reduction of the decoded still at
its projected size and applies scroll and perspective as texture coordinates.
Transparent borders can be omitted from immutable planes. The sampling
coordinates retain the original pivot and wrap period. Mildly minified
lit stills keep their linear mip chain, including the two-pixel alignment
of the first reduction. Cached material masks without reflections need
only the alpha channel. On wide orthographic planes, water flow and
shake can use a horizontal strip, with a sampling margin for the next
warp. The shader keeps the full plane coordinates for masks and motion.
Particle quads retain their logical dimensions
when the sampler can use the decoded mip directly.

On Apple GPUs, eligible SDR image batches blend in linear light in tile
memory and resolve over the existing display canvas. A precise blur with
subpixel offsets can combine taps in the same bilinear interval before
sampling. Lanczos2 presentation shares a five-by-five input footprint
across nine output pixels from 2× and sixteen from 3× in both axes.
Exact doubling retains its dedicated four-pixel kernel.

Root layers react to their distance from the center of the canvas even at
zero mouse influence. Children inherit their parent's displacement once.
Camera shake scales with the shorter canvas dimension and follows the
authored speed and roughness. Image lighting uses the surface position
before the camera moves. Lit generic images use authored RGB values for
diffuse and specular lighting, then return to the linear mesh target.
On flat SDR `genericimage4` layers with just a color texture, Shine and
God Rays extract highlights from the lit artwork. The local lighting
pass uses spare mesh capacity and keeps the light in scene coordinates.
Reflective materials and packed control maps retain mesh-stage lighting.
An RGB image embedded in a TEX keeps its channel values even if it carries
an ICC profile. Standalone images retain their normal color conversion.

Point, spot and tube lights keep their scene-space reach when a flat
camera zooms or stretches. Lit image planes use Schlick-GGX masking
for highlights at shallow angles. They use parallel view rays when
the scene specifies a separate perspective FOV override. The original
`genericimage2` lighting variant always uses parallel rays, takes the
first four visible lights and approximates point falloff with a bounded
inverse-square curve that fades to zero at the light radius.
Orthographic `genericimage3` materials also use parallel rays. Their
point, spot and tube lights use the radius as the reference distance
for inverse-square falloff and continue illuminating beyond it. Other
exports without the override retain a finite viewing distance.
Spotlights inherit in-plane rotation and accept reversed or equal cone
limits. Tube endpoints use local control points, with a centered span
for size-only tubes.

With volumetrics enabled, flat scenes add point and spot scattering once
over the completed artwork, before bloom. A light-only scene requires a
visible volume and explicit canvas dimensions. The Metal pass samples
eight positions per ray, limits its longest side to 2,048 pixels and
shares a 16,777,216 light-pixel budget across up to 16 lights. The
[light properties](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILightLayer.html)
include `castvolumetrics`, `density`, `volumetricsscattering` and
`volumetricsexponent`. Scattering is approximate. Projected texture
cookies and directional light volumes remain unsupported.

With shadows enabled, the first shadow-casting directional light in a
depth batch uses a fitted Metal depth map for lit mesh receivers. This
includes elevated receivers and skinned casters. The pass tests coverage
at 50%, stores the closest depth at 128–1,024 pixels per side and samples
a 3×3 neighborhood. Occlusion attenuates that light's direct contribution.
The backdrop still receives planar projected shadows. Point and spot
projections use the light's range, falloff, zoom and cone. Those lights
do not cast depth-mapped shadows onto other meshes. Additive and custom
mesh programs do not contribute to the map. The host quality setting
and authored `castshadow` switches both apply.

The seven-control `lens_distorsion` layout uses a fixed Metal pass.
It samples separate red, green and blue positions from the two radial
coefficients, focus, zoom and center offset. The lens type selects
aspect-correct or normalized coordinates. The optional mask uses its
red channel and can be inverted. The older size-based lens layout
still uses the Core Image approximation.

Swing displaces a feathered band relative to the authored hinge. Shake
and water flow read static RG88 displacement maps as independent axes.
Refraction accepts a separate opacity mask and samples the local backdrop
inside a copied composition. Lens flare uses the authored image height.
In seven-pass bokeh with a depth mask, the mask controls the blur radius
in viewport pixels, including on full-resolution image layers. Motion blur
weights the incoming sample by its accumulation rate. Its history keeps
native detail within a shared texture budget so narrow highlights can
still trigger a later Shine effect.

On an SDR display, an export
with both bloom profiles uses the standard strength and threshold even
when its fixed HDR strength is zero. Explicit `bloomhdr` settings and
animated HDR controls retain their own behavior.

Single-repeat scrolling stills can sample a decoded mip directly during
placement. Lit planes can also apply a following four-corner projection
in that draw. Masked scrolls and longer chains retain their separate passes.

Depth parallax uses a scalar focus plane and a smoothed pointer. Its higher
quality modes trace at most 24 or 64 depth samples per pixel. Shine uses
masked highlights, directional sampling and two blur passes with two
half-resolution single-channel targets. These are bounded approximations.
Use the [matched frame comparison](../docs/WEBSITE_SCENE_PREVIEWS.md#measuring-visual-agreement)
to check the output against a reference.

Clouds sample two independently scrolling fields with separate repeat
scales. The second sample turns a quarter turn. Coverage controls the
color ramp and the optional alpha output. Smoothness selects a mip level
of the supplied or local cloud texture. Scenes without a cloud texture
use procedural noise. Film grain reads packed noise channels independently
of transparency. VHS uses the same scrolling fields for grain, plus
tracking, channel offsets and dropout streaks. The timing of individual
streaks is approximate. Layer bloom preserves the source silhouette, with
approximate falloff for the multilevel filter.

Minified still images in packed scenes can use an authored half-size PNG
to preserve translucent detail. Flat layers without effects can request
this level when loading artwork. Optional levels share a
32 MiB allowance inside the decoded texture budget. Loose scenes skip
the reservation. Fractional placement preserves linear interpolation
at the image boundary and clips padding outside the projected quad.

Light shafts use separate noise, gradient and opacity textures. Corner
shafts spread to the opposite edges of a square. Direct quads apply beam
coverage to both color and alpha. Nitro uses two scrolling cloud samples
to light a narrow band between its thresholds, with separate opacity
handling for text. Standalone scenes without the stock textures still
use procedural approximations.

Custom effects can declare up to 24 dependencies matching the material
and shader files in their local passes. The list cannot load other
resources. A known interlocking-chain effect uses a fixed Metal distance
field with up to 80 ray steps per pixel and a 512-pixel long edge.
Lighting and shadows are approximate.

Custom materials can link a projection-only vertex shader that packs,
scales or scrolls the primary texture coordinates. This includes editor
fragments that read only `v_TexCoord`. The interpreter resolves mapped
project properties, repeats unpadded TEX images when their flags allow it,
and decodes normal maps using the original texture format. The combined
program must fit 64 steps. Arbitrary vertex programs remain unsupported.

For selected stock materials, Keira recognizes a pair of local shader files
by digest and selects a fixed Metal implementation. This covers the moving
terrain and striped sun in Neon Sunset, the car's paint, glass and reflected
floor, Ricepod's exhaust, the helix in DNA Fragment, the audio response in
Demon Core and Retro's animated pattern and grain. The renderer reads the
user's assets and property values at runtime. The
[renderer coverage notes](../docs/SCENE_RENDERER_COMPONENT.md#stock-materials-and-cameras)
describe the input limits and visual differences that still need checking.

Exported layer position, angle and scale animations require all three
channel arrays. An empty array sets the component to zero. Omitting
one array leaves the whole transform at its authored value. Coordinates
are absolute unless the animation contains the `relative` key. The Windows
player treats even an explicit `false` as an offset request.

Exported animation channels use half-segment horizontal handle units.
An omitted handle stays on its key. Stepped values change over the last
authored frame before the destination, independently of display refresh.

Direct text links accept text input and string choices. A slider or checkbox
linked to the text itself keeps the authored fallback. The same slider can
still control a numeric field such as point size.

Adjustable compositions draw contiguous flat image and text children into
the parent rectangle before filtering, tinting and fading the group. With
`copybackground` off the group starts transparent. An image with zero
opacity can still anchor visible children. A hidden parent hides the group.
A scene with animated coverage may begin with a blank frame.

When many overlapping sprites exceed the particle fill budget, the
presenter can retry on a smaller working surface and scale the result to
the requested display. The same 960 × 540 area floor applies as for
framebuffer pressure. Exact-size draws, simulation limits and draw-call
limits remain strict.

A particle instance rate scales simulation time. Simple continuous
emitters in desktop exports run their authored warmup before that rate
takes effect. Timed bursts, turbulent launches and animated clocks
generally scale warmup with playback. Slow continuous emitters can use
the full warmup when scaling would suppress an entire generation.
A zero clock suppresses the initial burst as well as subsequent births. Emitter
frequency defaults to 10 Hz. Count scales the frequency independently of
the instantaneous burst. The first periodic birth follows one interval.
For a fixed lifetime with continuous emission and no burst, a full pool
suspends that interval until a slot becomes available.
Scripted counts use up to 512 samples per emitter to preserve birth times
across changes. Older samples combine in pairs, which can shift the ages
of long-lived particles. Empty control point slots retain their indices.
Each random particle color uses one interpolation factor across all three
channels. A desktop color picker recenters the random gradient on the
selected tint. On SDR surfaces, translucent particles saturate overbright
colors before opacity blending. Independent random launches can still
differ in position and brightness between recordings.

Large local MP3 and FLAC tracks and selected self-contained MP4 textures
can use pinned file ranges. The renderer checks container metadata before
playback and confines reads to 256 KiB chunks inside the selected file or
package entry. Each stream is limited to 512 MiB. The movie reader keeps
up to 8 MiB of immutable metadata and accepts a single media payload.
An in-memory video texture can also carry a self-contained fragmented MP4.
Each numbered fragment must address contiguous samples inside its own
following media box. External references and segmented audio stay blocked.
In-memory Ogg audio requires a local Vorbis decoder. The loader rejects
chained and multiplexed streams. No external player or codec is fetched.

See the [scene feature map](../docs/SCENE_FEATURE_COVERAGE.md) for supported exports and gaps.
[SceneScript](SCENESCRIPT.md) remains opt-in. Windowless scene checks can
use serialized property values for scripts in the scene and its materials.
Render acceptance, frame-to-frame motion and visual agreement are separate
measurements. See the [scene limits](../docs/SCENE_RENDERER_COMPONENT.md#windowless-scene-checks)
for GPU budgets and interpretation of the samples.

Run `swift test --package-path KeiraRenderer` from the repository root for unit
tests. Run `KEIRA_RENDERER=mit ./script/build_scene_renderer.sh test --configuration Debug`
for the signed helper and cross-process preview test. See the
[implementation and acceptance guide](../docs/SCENE_RENDERER_COMPONENT.md)
for coverage, limitations and how to compare implementations. The
[property script and path guide](SCENESCRIPT.md) lists the opt-in interpreter’s
supported operations, resource limits and path format assumptions.

Public references include [texture format notes](https://github.com/shlTou/we-tex-extract/blob/main/docs/FORMAT.md),
[RePKG format documentation](https://github.com/notscuffed/repkg),
[scene layers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILayer.html)
and [timelines](https://docs.wallpaperengine.io/en/scene/timeline/introduction.html).
These are references for file layouts and behavior. The tests build their own fixtures.
