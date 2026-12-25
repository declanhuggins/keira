# Scene runtime and compatibility notes

The [Swift provider guide](SCENE_RENDERER_COMPONENT.md) is authoritative for the in-tree implementation. The detailed rendering notes below cover the external compatibility build and the shared host protocol.

Wallpaper Engine Scene support is a rendering-engine problem, not only a
package-extraction problem. Keira's renderer must decode versioned packages,
textures, models, materials, particles, Puppet data and video textures;
reproduce the scene graph and effects; translate shaders to Metal; host
SceneScript; and react to properties, audio, input and playback policy.

Keira separates four claims:

1. **Acquisition** obtains the user's original Workshop project directory.
2. **Container support** safely inspects known PKGV0001–PKGV0025 packages.
3. **Rendering** is isolated in a separate process and
   executed by the bundled `KeiraSceneRenderer.app` helper.
4. **Compatibility** remains experimental and is not official Wallpaper Engine
   compatibility.

Unpacking is optional and is never required for playback.

Flat image layers without effects can retain the first smaller PNG in a
packed TEX file for minification. Each dimension halves and rounds down
to at least one pixel. This preserves the artist's coverage on translucent
details. The optional images share up to 32 MiB of the decoded texture
budget. When no suitable level is available, the renderer generates mip
levels as needed. Animated textures and sprite sheets keep their frame
boundaries. Direct-draw light shafts apply coverage once, in
the shader, for both linear and radial projections. Shine accounts for coverage
already baked into the material when extracting and recombining rays, including
translucent texels on layers set to full opacity. Copy-background passes stay
separate. Color blending uses the same cropped canvas coordinates as the
regular composite for auto-sized layers.

During animated camera zooms, fitted still images can reuse a slightly
larger intermediate across adjacent frames. The camera transform stays
continuous. The extra pixels count against the existing detail allowance.
Only the ordered Metal queue can recycle an intermediate after its last
consumer. Static grayscale shine masks can cull empty regions beyond the
reach of every spoke and blur sample. Depth of field downsamples only the
defocused branch, keeping the original image and depth mask at their input
resolution.

Procedural perspective effects keep the authored texture coordinates through
the projective transform. The built-in tiling noise texture uses filtered mip
levels for minification. Particle rotation ranges accept independent lower and
upper bounds, with scalar endpoints interpreted as rotation around Z.
An exported [Rotation random initializer](https://docs.wallpaperengine.io/en/scene/particles/component/initializer.html)
with neither bound chooses a full turn around Z, including on animated
sprite sheets. Explicit zero keeps the sprite facing forward.
When a particle instance supplies both color and alpha directly, its color
replaces the random spawn tint while preserving the random sequence. Inherited
and color-only tints still modulate it. Repeated identical static Puppet tracks
no longer dilute a moving joint in another active clip. A stationary bind
key also leaves another clip's static placement of a mesh piece intact.

Copied composition groups size half- and quarter-resolution effect targets
from the group's own canvas. This preserves the authored blur radius when
the group is rendered at a different resolution from the viewport.

## In-tree provider

The Swift provider builds its own graph and shares the existing host protocol.
It validates each warm load before replacing the current surface. It advertises
`host-spectrum-v1` only for an enabled listener. The host sends
`set-spectrum-v1` messages carrying 128 base64-encoded amplitude bytes in
`bins`, 64 per channel. On peaks above unity an optional `peaks` field
adds 128 bytes encoded the same way. Each excess byte adds its value
divided by 51 to a saturated bin, up to a total of 6. Legacy readers
continue to see the clipped values. A pause, release or control-pipe
close ends the capture lease.
No raw audio, script source or arbitrary paths travel in spectrum messages.

**Share media metadata with Scene wallpapers** is a separate opt-in, off by
default. It also requires SceneScript. The app uses its existing media reader
for subscribed desktop scenes. A player may publish private browser media.
The bundled provider advertises `host-media-v1` for recognized handlers at
readiness. Once per second the host can send a `set-media-v1` JSON line
containing a `track` with playback state, title, artist, album title, album
artist, duration and position in whole seconds. Each line fits 512 bytes including
the newline. The host shortens long labels at UTF-8 scalar boundaries.
When the local player supplies embedded JPEG or PNG artwork, the host can
include five 24-bit RGB colors in the optional `colors` array. It only
samples images up to 4 MiB, 8192 pixels per side and 32 megapixels total.
It never requests remote artwork. Artwork bytes, source identifiers and
player controls stay out of the message. A message without
`track` clears the session. A stopped track clears labels while retaining
enabled status. Pausing the scene, locking the screen, switching projects or
revoking access stops delivery. Stale data expires after five seconds.
Previews, warmup providers, mobile renditions and external helpers receive
no media updates.

Desktop rendering uses an AppKit display link. Offscreen sessions use an
independent clock. Both suspend periodic work on a static graph. Frame times
can reduce automatic resolution in eighth-size steps to 50%, with a longer
recovery interval. Fixed output scaling never changes automatically.
Preview consumers request framed pixels explicitly to match the export.
See the [comparison procedure](SCENE_RENDERER_COMPONENT.md) and the
[property interpreter](../KeiraRenderer/SCENESCRIPT.md).

## Runtime protocol

Scene playback is disabled by default. The user supplies Wallpaper Engine's
shared `assets` directory, then can separately opt into SceneScript and system
audio response.

For each launch, Keira:

- validates a regular, non-symlinked `project.json` and its selected Scene package;
- launches one bundled helper per assigned display with paths plus a stable display UUID, FPS, quality, scaling, mute,
  interaction, audio-response, SceneScript, and user-property settings;
- creates a unique status path and launch token;
- accepts readiness only when token, child PID and protocol version match and
  the helper reports a rendered first frame;
- permits a pending Scene to render its first frame while the outgoing video
  covers the desktop window. Otherwise the host could wait on a Scene whose
  display link is suspended until that same video disappears. Explicit pause
  and playback suspension still take precedence.
- treats the provider's early `starting` report only as a bootstrap diagnostic,
  never as the first-frame commit boundary;
- handles capability-gated live Scene switches as a warm replacement: the
  current scene continues receiving display-link frames while the next scene
  is parsed and renders once on a detached Metal layer. The helper performs
  the destructive layer handoff only after that GPU warm-up succeeds, then
  reports readiness after the replacement's first frame reaches the real
  desktop layer. A parse, setup, or warm-up failure leaves the current scene
  running. When browsing with an active wallpaper, automatic Scene selections
  update the library immediately and wait 250 ms after the last selection
  before requesting a replacement. Returning to the active wallpaper during
  that wait keeps its existing window. Explicit Apply and startup skip the wait.
  The host keeps only the latest waiting selection. From the first superseding
  selection it gives an issued command up to three seconds to finish when a
  running provider owns the desktop, or 750 ms during startup. This keeps
  slower switches from tearing down the visible window. New desktop renderer windows
  open at full size with AppKit animation disabled.
  Explicit Stop and non-Scene selections cancel immediately. Different saved
  framing settings can share a provider with live presentation support. The host
  includes the framing in `load-project-v1` when the provider advertises
  `switch-presentation-v1`. The renderer validates it before loading and
  applies it at handoff without waiting for a second host command. Older live
  providers receive a separate update once the switch succeeds.
- asks the bundled helper to atomically export that GPU-completed first frame
  to a unique, bounded path inside Keira's system-wallpaper cache; the host
  accepts the first complete GPU frame immediately with `async-snapshot-v1`.
  The host checks the apply generation and validates the PNG separately for
  up to five seconds before promoting it to a stable per-project fallback.
  Each capable switch gets a distinct `fallbackSnapshotPath`. Legacy providers
  retain their original synchronous handoff;
- sends menu and Playback settings mute changes over the existing provider's
  stdin using `set-muted-v1` when it advertises `live-muted-v1`. No project
  switch is requested. Zero-volume projects and playback-policy mutes stay
  silent when global mute is cleared. A released provider receives the current
  preference when it next launches. Legacy providers without live mute support
  pick up changes on the next launch or project switch.
- applies output scaling and free framing, horizontal flip,
  Core Image filters, tint, brightness, contrast, saturation, hue shift, and playback rate through the capability-gated
  `live-presentation-v1` command; the same values are launch inputs so release
  and resume preserve them. The optional `imageFilterStrength` field accepts
  a finite number clamped to 0–1 and defaults to 1, including on project switches.
  Its launch counterpart is `KEIRA_SCENE_PRESENTATION_FILTER_STRENGTH`.
  The helper applies the recipe to its desktop layer. Native IOSurfaces
  carry unfiltered pixels, so the extension applies the same recipe exactly
  once using the published filter ID and strength. The scene clock and video layers support 0.25× to 2×,
  with zero reserved for pause. Scene sound layers have a minimum speed of 0.5×.
  Free mode fits the complete canvas first. Horizontal
  and vertical offsets are percentages of the full viewport width and height.
  Zero centers the canvas. At 100% zoom, ±50% moves its center to the display
  edge and ±100% moves the full canvas offscreen. Each offset is absolute
  and independent of zoom and horizontal flip.
- sends `SIGUSR1` / `SIGUSR2` for pause and resume. The helper keeps its display
  link running through the final pause frame, then stops it until a Scene
  wallpaper or preview needs frames again. A window occlusion change also
  updates the link, and an AVFoundation-only surface uses the link only while
  changing playback rate;
- terminates the owned process for stop/free-memory and prevents orphaning by
  having the helper watch the Keira parent PID;
- uses an optional token-matched IOSurface session for the native wallpaper and
  Lock Screen extension, falling back to a desktop-level renderer window if the
  native host has no live surface. If a live native host fails to acknowledge
  the exact Scene session within the short post-frame deadline, Keira
  suppresses that route for later Scene applies in the current app session.
  Those applies stay in the desktop provider and reuse its warm texture and
  shader caches instead
  of paying the same timeout and cold provider relaunch repeatedly.

### Live wallpaper settings

The host sends integral numeric properties in decimal form without a trailing
fraction. For a scene option link, the nested `user.condition` is the option
value itself. Inspector visibility expressions are evaluated separately.

The compatibility provider resolves linked text, point size, animation layer
visibility, rate and blend, and particle overrides at startup and after a
property batch. It preserves playback time across animation changes and
invalidates only particle simulations whose initialization inputs changed.
Fixed particle colors preserve the authored initializer until the picker
changes. Other initializers can use different color math.

### Desktop preparation and fidelity

The texture cache uses CommonCrypto streaming SHA-256 on macOS to preserve
content identity across packages without running scalar hash rounds per byte.
The bundled desktop helper reuses translated Metal source and reflection across
processes. Its private cache in `~/Library/Caches/KeiraShaderTranslations` has
1,024 slots of at most 512 KiB each. A changed source, compiler build, target,
format, or define set invalidates reuse. A bad digest or failed library compile
falls back to normal translation. Live Metal pipelines remain process-local.

With Scene playback enabled, library arrivals, selection and upcoming playlist
items can prime this cache. A single background provider processes a queue
of at most four items after a two-second delay. It stays transparent, runs at
10 FPS, and receives no native session, scripts, interaction or audio. The host
skips work on battery, in low power mode, under thermal pressure, during sleep,
lock, manual pause or fullscreen activity. A foreground Scene apply cancels
preparation. Four in-memory loading images of up to 1,600 pixels on the long
edge can cover the primary desktop during compatible switches. Scripted scenes
only reuse a still from actual playback. Spanning and per-display overrides do
not use this overlay.

SceneScript reports output pixels separately from the authored canvas.
With SceneScript enabled, live wallpaper edits refresh `engine.userProperties`
and the script's bound controls before `applyUserProperties` receives the
changed keys. The renderer keeps script state and timers across edits.
Pointer events distinguish local, world and screen positions, support overlapping
targets, honor solid propagation blockers and retain drag capture until release.
Clicks require a press and release over the target. Texture alpha and named
Puppet hit regions are not modeled by these rectangular hit tests.

Opt-in audio response exposes left, right and average spectra at 16, 32 and
64 bands. Mono streams supply both channels. Material-video AVPlayers remain
silent. Playback of authored Scene sound layers is independent of audio response
and requires no system-audio capture.
Flat scenes support point and spotlight volume scattering with authored inner
and outer cone angles and projected spot cookies. Equal cone angles produce a
hard edge. Reversed angles are ordered consistently for direct LightingV1
materials and volume scattering.

Scene color intermediates retain floating-point headroom. With post-processing
enabled, the desktop host sets `KEIRA_SCENE_HDR_POST_PROCESSING=1` to honor
the HDR flag of each Scene. Standalone captures without this flag retain
standard tint and bloom, with channel clipping on SDR presentation. The HDR
path applies authored brightness to image and text layers, retains bright
volume scattering for bloom, and rolls off highlights on SDR drawables.
Floating-point output preserves extended values within half-float range.
This does not enable display EDR. Standard bloom clamps highlights and its
composite to the SDR range even on floating-point capture surfaces.

For the MIT renderer on SDR displays, an export containing complete
standard bloom settings and a fixed HDR strength uses the standard profile
unless it explicitly selects HDR bloom. A fixed HDR strength of zero only
disables the HDR glow. Animated HDR strength retains its authored track.

HDR bloom accepts thresholds above 1. Missing HDR strength or threshold
values fall back to their individual legacy settings. Feather controls a
quadratic transition across the threshold. Each HDR level halves the width
and height, up to eight levels. Scatter scales each coarser level during
reconstruction. Standard bloom keeps a single separable blur. Disabling
post-processing turns off scene bloom and HDR exposure. Authored layer
effects still run as a complete chain, including the deferred final pass.

Layer bloom retains the artwork's original coverage. Single-level bloom
screens the blurred highlights over the artwork. The four-level pyramid
uses an additive halo with radius-dependent exposure. Its blur approximates
the spread of the successive reductions and expansions. The Clouds effect
uses two pairs of repeat scales and two
speeds in layer heights per second. Smoothness selects a fractional mip
level on the cloud texture. A procedural fallback handles missing stock
noise. Film Grain treats the alpha of its noise map as a data channel.
An opacity mask still limits the effect independently.

Direct corner shafts use a centered square in layer-height units. An
emitter outside the image can still shine into it. The default linear
shaft weights its emitted light by its coverage. The separate gradient
mode retains its attenuation. The beam noise and falloff are approximate.

Simple Audio Bars places low frequencies at the top of a stack of
horizontal bars and at the left of a row of vertical bars. Stereo
expansion is independent of frequency order. Above-unity peaks survive
band interpolation and gain. The final bar length is clipped to the layer.

Image alignment uses the layer bounds before effect padding, puppet
deformation or reconstruction of an autosize canvas. In screen coordinates
a top anchor places the center half a height below the origin. Flat images,
skinned meshes and attachment mapping use the same local displacement.
Text retains its own layout rules.
One terminal line break ends the final text row. Additional breaks still
produce blank rows. This affects bottom alignment and row limits on logs.

Linked background, parallax, layer depth and bloom settings resolve before
frame evaluation, including after live property edits. Image RGB tracks
leave layer opacity independent. Camera shake samples amplitude, roughness
and speed tracks at scene time, even when the fallback is zero. SDR Hard
Mix compares the sum of rounded 8-bit channels against 255 before applying
foreground opacity.

Embedded RGB images in packed textures retain their authored channel values.
The ImageIO decoder uses the same RGB profile for source and destination so
a display profile cannot change shader inputs.

Authored camera parallax includes both a pointer-driven shift and a shift based
on each root's origin relative to the Scene center. Omitted root depth uses the
regular `1 1` plane when camera parallax is enabled. Explicit zero depth remains
fixed. Orthographic image lighting uses surface coordinates before the camera
shift. The projection still moves the finished image with the pointer.
LightingV1 point, spot, and tube lights pass authored intensity as a
radiance multiplier, with radius and falloff carried separately. A vector
control point specifies a tube's second endpoint in local space. Size-only
tubes keep their centered span.

Material controls bind to each shader stage independently when the stages
give different controls the same uniform name. For example, foliage uses
`speed` for vertex motion and `speeduv` for texture motion. A shared uniform
with metadata on only one stage still inherits that metadata on the other.
The composite shader also binds authored tint, opacity and sampling offset
when their material annotations occur only in a shared shader include.
The VHS pass uses two scrolling noise fields, a row offset for tracking
and a moving distortion band. Each field selects mip levels from its own
texel footprint before the dropout threshold, including the more tightly
spaced scan lines. Dropouts can brighten or invert the signal.
The exact streaks and timing are approximate. The pass recovers straight
color before interpolating each displaced channel. Color beneath zero
alpha can be lost when the source is premultiplied. The primary sample's
coverage moves with the red channel and gates the combined signal so
later shine passes cannot amplify noise on transparent pixels.
Shine separates emitted light from surface opacity at the transparent
edge of a sprite. It fades in recovered surface color over the first
four 8-bit alpha values to avoid a hard outline. When VHS samples the
straight-color shine output, the same coverage ramp prevents blurred rays
from exposing the image's transparent border.

Local lighting passes place the flat quad halfway through the depth range
so a model transform and its inverse cannot clip it at the near plane due
to rounding. The final scene pass still uses the authored depth.
Transparent text blocks without a width constraint use their glyph bounds
for alignment. Opaque or constrained blocks retain their authored padding.

Generated image rectangles draw on both sides, including direct scene
passes whose material specifies normal face culling. Authored models
retain their own winding and culling rules.
Orthographic images keep their canvas coordinates when a flat scene
enables depth testing. Perspective layers and model-space attachments
retain their camera projection. Composition layers use the authored
rotation in Y-up clip space. A rotated local adjustment layer samples
the corresponding rotated background before filtering, keeping underlying
features aligned when the result is drawn back. The scene clear color accepts a property
binding as well as a literal RGB value.

Intermediate audio bars preserve their color when a later pass supplies
the output alpha. Additive bars that replace coverage sample the backdrop
unless the layer explicitly disables background copying.

Camera zoom changes the visible orthographic extent while retaining the
authored canvas and output resolution. Scalar tracks drive zoom, light radius
and intensity, and particle instance opacity. Opacity changes also affect
particles emitted earlier. SceneScript visibility applies to light nodes
before the renderer builds its light list.

Puppet clipping masks are generated before the color draws. The color pass
keeps the original palette order, including ordinary layers between masks.
A full-canvas opacity adjustment with an artistic blend mode blends a
snapshot of the scene back over its source. A translucent fullscreen
layer uses its final opacity pass to blend the filtered image over the
original scene. At zero opacity the scene remains visible, even when
the renderer skips a zero-radius blur. Local filters that sample the
backdrop apply their authored layer blend to the filtered result before
compositing it over the original artwork. Translucent draws clamp final
source coverage to 0–1 on floating-point targets so an effect that adds
alpha cannot subtract the background. HDR color stays unbounded.
Ordinary childless opacity masks remain inert.

Rotating cropped quads uses the visible artwork as
the pivot, except for nonuniform or mirrored effect canvases. Grouped
layers convert world Y using the authored canvas height before applying
the zoomed viewport. Flat, full-scene project snapshots reserve a fixed
border for camera shake. This is bounded to 5% of the shorter axis or 64
scene units per side, whichever is smaller. Extreme shake can exceed it.

The attachment transform projects bone axes as directions. Subtracting
two large translated positions loses precision and causes visible jitter
on long attachment chains. Text alignment offsets rotate with the layer
around its authored anchor. Centered single-line labels use the font ascent
and the last visible glyph edge. A text script starts with the authored
label. If a custom day list has no entry for today, the renderer preserves
the existing label. Standard date placeholders still have a native fallback.
Active lit image effects use the source canvas center even when a static
block-compressed texture has been trimmed for upload. The padding offset
rotates and scales with the surface. Disabled effects leave the direct
image placement unchanged.

Particle emitter transforms consume animated node channels before script
writes. Parent and child sphere emitters sample on their active axes,
then apply direction weights. Exported `sphererandom` emitters default
to the XY plane. With the default exponent and no cone, the radius
follows a uniform ball projected onto the active axes. The emitter maps
that radius into the authored distance range before applying axis weights.
With three active axes a flat camera sees the XY projection of the
resulting 3D point. Exported perspective sprites retain their opacity
as they approach the camera, up to the near clipping plane.
A nonzero sign component selects a hemisphere. A unit-duration
sprite sheet with no animation settings advances once over the particle
lifetime. Explicitly timed sheets keep their own clock.

Position tracks default to absolute values and preserve the base position on
unkeyed axes. An explicit `relative` flag enables offsets. Particles and
lights attached to a puppet inherit the evaluated bone transform.

The instance playback rate advances elapsed particle time. Zero stops the
clock before any initial burst. Continuous emitters with fixed playback,
emission, count and spawn opacity can run their full authored pre-roll
before playback scaling. This applies to exported emitters, including
gusts, without a burst, delay or duration. Independent children in an
exported system inherit the layer's playback rate unless they have their
own instance settings. Loose scenes normally scale pre-roll by the playback
rate. They use the full pre-roll if it covers the shortest particle lifetime
and scaling would eliminate all initial births. Timed bursts and animated
clocks keep their scaled pre-roll.

For alpha and size oscillation each particle draws a stable peak between
the authored minimum and maximum. The oscillation runs from the minimum
to that peak. An omitted alpha maximum defaults to one. Phase offsets for
these two operators shift particle age in seconds before multiplication by
angular frequency.

A direct instance rate link to the reserved
property `rate` reads the desktop playback percentage (100 at normal speed).
Keira applies its own playback speed to scene time. The emitter's separate
rate defaults to 10 births per second. The first continuous birth occurs
after one interval. Count scales continuous emission only. An explicit
instantaneous burst can fire even at zero count or zero emission frequency.
During live playback a standalone sprite emitter pauses its fractional
countdown while every slot is occupied. The expiring sprite is drawn
through its last simulation step. The next free slot resumes the countdown.
The Swift provider computes this cycle directly for periodic, fixed-lifetime
emitters without a burst. Random lifetimes, pre-roll, child systems and
trails can still differ between the two providers.

Both providers use display presentation timestamps where available. Offscreen
ticks use monotonic host time. The display cap limits submissions. Particles
use the same elapsed animation interval as keyframes. In particular, a 10 fps
interval advances the simulation by 100 ms at normal speed. The 250 ms
wake guard remains in place. Camera and audio filters retain their own
smoothing. Spawn times are still quantized by the rendered frames.

Sparse emitters can reconstruct up to 30 seconds of history. Dense
integrated systems keep a bounded simulation budget with an eight-second
floor. When an emitter fills a pool before any particle expires, the first
births keep their slots, as they do during live playback.
Particle count and size tracks affect subsequent births. Animated color uses
the same vector sampler as the light tracks. A particle simulated before
timeline zero starts with neutral animated opacity if the first key is open.
Static opacity and explicit zero still apply. This pre-roll behavior is
an approximation based on short-lived plumes in the Windows reference.

For non-rope turbulent velocity, missing axes default to local Y and Z.
Exported scenes use the authored launch speed in scene units per second
independently of lifetime. Loose scenes retain the 1.8-second reference
lifetime for isolated scalar gusts. Prewarmed particles sample noise at birth.
Continuous turbulence converts field travel from scene units to noise
coordinates using the spatial scale during both prewarming and live playback.
Turbulence noise and the loose-scene scalar travel factor remain approximations.

An exported particle color picker shifts both endpoints of a color change
by the same HSV offset from the fixed spawn swatch or opening color.
The emitter interpolates the resulting RGB values over particle age and
applies the instance tint to the sprite. For a random spawn color range,
the picker shifts both endpoints by the HSV difference from their RGB
midpoint. Each particle samples the shifted gradient with one interpolation
weight across all channels and receives the instance tint at draw time.

Particle sprites and event children pass half extents to the vertex stream.
Emitter launch speed includes the system instance speed and, for event children,
the parent instance speed. Exported emitters apply instance speed to gravity
as well. Their sprite trails can shrink to zero length at rest unless an
explicit minimum is set. Both paths apply the authored `lifetimerandom`
exponent to the uniform sample before mapping it to the lifetime range.
An omitted event child probability defaults to one. Explicit zero disables it.

Exported `sizechange`, `alphachange` and `colorchange` operators default
to an end value of zero. The instance size scales both the initial diameter
and the `sizechange` range, including the period before the ramp starts.

Audio-reactive particle emitters vary the continuous spawn rate with the
mean of their selected 64-band spectrum range and the authored response
bounds. The emitter selects the left channel, right channel or stereo mean.
The simulation keeps fractional births across frames and leaves already
emitted particles on their normal lifetime clock.

A passthrough group with only particle children and an implicit background
uses the scene for its filter input. Mask-only groups, explicit background
settings and named layer dependencies retain their local composition rules.

When particles precede a project layer with effects and no explicit image
children, the filter samples the scene at its authored position. Grouping only
the images early would leave intervening particles outside the filter.

When a control-point force omits its radius, Keira estimates a local radius
of 128 scene units. An explicit zero retains unbounded influence.

A grouped Puppet keeps the root parallax displacement in the local canvas.
Background composition effects project the source layer into that canvas
and sample its previously drawn siblings with top-origin texture coordinates.

SDR layer blend equations use normalized source and backdrop channels,
including when a bright effect arrived through a float texture. This prevents
Hard Light from turning a saturated highlight into a dark or inverted spot.
HDR composites retain extended range.

Lit orthographic image and Puppet materials use parallel view rays for
lighting and reflections. Materials that shade in straight color apply
coverage once when writing premultiplied output, so partial opacity preserves
soft cloud borders and translucent overlays. A pulse can request straight
material color only while it still consumes the original layer. Prior passes
that replace the layer require premultiplied input. Auxiliary targets leave
the current layer unchanged. Scene-space image materials keep
their world-space lighting positions when drawn into local effect textures.
Deferred effects consume the shaded material output whenever lighting or
reflections are active.

Legacy image reflections use a top-left texture origin for the projected
position and normal offset. Explicit level-of-detail reads from mipmapped
render targets honor the material's roughness. Direct reflective models sample
the current scene with trilinear mip filtering, including explicitly bound
`_rt_MipMappedFrameBuffer` targets. The first model sees the authored clear
color when no earlier layer has drawn. Reflections depend on existing scene
pixels and cannot reveal occluded surfaces.

For `generic4` models, the first visible shadow-casting directional light
with valid cascade distances uses up to three 256 × 256 reverse-depth views.
The far view follows the largest opaque caster. Smaller casters can anchor
independent near and middle views, selected by projected size. Each view
includes intersecting opaque casters and snaps its center to a shadow texel.
All active views share one Metal depth pass into a 768 × 256 atlas. Set
`SCENE_DIRECTIONAL_SHADOW_TRACE=1` for per-view bounds and depth diagnostics.
This path does not implement translucent shadow casters or point-light shadows.

The legacy orthographic image
path excludes point lights whose radius lies entirely beyond a canvas edge.
The light list stays in the same order as animated lights cross an edge.
Transformed adjustment layers sample painted masks in layer coordinates
even when the layer extends past every edge of the screen.

The opt-in battery rendering budget caps Scene frame rate and internal render
resolution while the wallpaper can play. It uses the same bounded launch-time
configuration as the standard quality controls. When the effective budget
changes, affected Scene providers are replaced using the existing staged
renderer handoff.

Each provider writes to its own regular file below
`~/Library/Logs/Keira/SceneRuntime`. Multi-display providers never share or
truncate the same log. The Library's Reveal Scene Runtime Log action selects
the most recently modified isolated log while retaining compatibility with the
older `~/Library/Logs/Keira/scene-runtime.log` location.

The desktop provider starts authored sound layers after the first presented
frame. A serial queue prepares AVAudioPlayer instances from local asset bytes,
including packed clips. A Scene can use up to 16 layers, 64 MiB per clip and
128 MiB total. Loop and single modes use the first clip. Random mode selects
among valid local clips in the first 64 entries and observes the authored
minimum and maximum delays between tracks. Script-triggered starts, initially
silent layers and formats the system player cannot decode are unsupported.

Live wallpaper volume multiplies each layer's own volume and visibility.
The audio rate follows playback speed within 0.5–2×. Mute and pause preserve
playheads, and a completed single clip stays finished. The host suppresses
duplicate copies of the same project on mirrored displays and silences the mix
while locked. Preview, preparation and rendition tasks stay silent.

## Build and development overrides

The normal app build always compiles the renderer from this checkout:

```sh
./script/build_and_run.sh --build-only
```

The renderer-only build and tests are:

```sh
./script/build_scene_renderer.sh build
./script/build_scene_renderer.sh test
```

For protocol development only, set `KEIRA_ALLOW_EXTERNAL_SCENE_RUNTIME=1` and
`KEIRA_SCENE_RUNTIME_PATH=/absolute/path/to/a/compatible.app` before launching
Keira. Ordinary users never need this override, and the old persisted runtime
picker is no longer exposed.

## Current compatibility work

The maintained source includes Keira's protocol, native surface, Lock Screen,
headless input, rendering, corpus, audio/input, and upstream-compatibility
corrections. Focused renderer tests cover package/texture compatibility, shader
translation, layer and mask policies, HDR output, camera/parallax behavior,
particles, Puppet binary layouts, and control commands.
The `scene_lighting_metal_tests` target uses synthetic floating-point textures
to check reflection mip levels, bloom thresholds and light volumes with the
production Metal shaders. CTest skips this test when no Metal device is present.

The shader translator accepts HLSL-style multiplication between float vectors
of different widths in Wallpaper Engine exports. It uses the leading components
of the wider operand and preserves the shader's declared varying layout.

Scene camera shake translates the camera along two sinusoidal axes. Windows
marker tests at speeds 0.5, 1, and 2 measured horizontal rates of approximately
0.25, 1, and 4 radians per second. The vertical rate is 1.333 times the horizontal
rate. Speed zero holds the initial offset. Roughness preserves the direction
of the planar offset and raises its length to the cube of the authored
roughness. Roughness 0 and 1 keep the unmodified waves. At roughness 2, the
eighth-power response boosts peaks and suppresses small displacements.
A layer's Shake effect evaluates its own authored shader.

In exported scenes the pointer and the shaken camera use the same parallax
delay. At 60 Hz each step covers `(3 - delay) / 18` of the remaining
distance. Other frame rates use the equivalent elapsed-time decay. An
omitted delay defaults to 0.1, zero responds immediately, and 3 holds the
initial position. Layer depth scales the resulting translation. Layers at
zero depth receive the camera offset alone.

Effects receive the smoothed camera parallax position in Y-up coordinates
through `g_ParallaxPosition`. Image layer motion uses screen-space transforms.

Image-rooted child origins stay in Y-up coordinates through hierarchy
evaluation. Projection converts them to screen coordinates once, including
uncropped images and reconstructed autosize canvases. Pure transform-node
subtrees that already use screen coordinates keep that basis.

Children in an authored compose canvas use their full owner-relative
affine basis. The completed canvas applies the owner transform once on
composite. A standalone local compose effect also respects an explicit
`copybackground` value. An audio-bar generator configured to intersect
the source alpha can sample the implicit backdrop. Disabled generators
keep a transparent canvas for their remaining local effects. During shader
translation, HLSL boolean multipliers become numeric masks in GLSL.

Local adjustment layers retain the sign of their scale when the canvas
is composited. Scaled background blur runs in the authored canvas even
when it extends past the viewport. Half- and quarter-resolution composition
buffers for a copied background follow its local canvas. Feedback buffers with a positive
`fit` use an aspect-preserving grid with that long edge, capped at 8192.
This keeps pointer forces and masks in the same simulation coordinates.
Cursor Ripple integrates motion at 60 Hz with at most eight steps per frame.
Speed, stroke width and refraction follow the layer's pixel aspect ratio.
Painted obstacles block both injection and propagation. A gap longer than
250 ms starts a new stroke so resuming playback cannot draw a wake across
the surface. Other shaders see the original pointer history.

The scene clock starts its first elapsed interval at command submission.
Puppet tracks and script clocks follow elapsed scene time, including zero
on repeated timestamps. Layers without transition settings keep their
weight through reversals. Looping additive puppet tracks use bind-relative
offsets unless multiple tracks share an identical opening pose for a bone.
That shared pose is applied once so packed rigs stay assembled. A raw puppet texture prepass defers tint to the
final skinned draw. Particle instance exposure follows the same standard
and HDR post-processing selection as image exposure.

For opted-in scenes, the host analyzes the latest 2048 samples per channel
at about 30 Hz, independently of display refresh. It removes DC and applies a
rectangular FFT window. At 48 kHz the first 32 bands use individual bins.
Higher bands retain peaks over progressively wider frequency ranges.
The mapping accounts for the output device's sample rate.

A square-root amplitude response preserves low-level movement. Both stereo
channels share a bounded gain that follows the strongest band and holds in
silence. A slower local envelope follows each group of four stereo bands.
New peaks in a quiet frequency range can briefly exceed unity, as allowed by
[AudioBuffers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/AudioBuffers.html).
The attack and release curves approximate the recorded tone response.
SceneScript's 16- and 32-band buffers retain each channel's peak
in each group before calculating the stereo mean. Fixed diagnostic spectra
bypass host analysis. Web wallpapers keep their own spectrum analysis on
the shared capture lease.

Direct text links accept text input and string choices. A slider or checkbox
linked to the text itself keeps the authored fallback. The same slider can
still control a numeric field such as point size.

For simple, vertically centered single-line labels using local font files
or `systemfont_` aliases,
the renderer measures point size on a 1/64-point grid at 300 dpi. It uses
whole-pixel advances including pair adjustments, aligns the final visible
edge, and centers the baseline using the font ascent. When substituting
Menlo for Consolas it also matches the Windows character cell width.
Scripted builds use
the [shared rasterizer](../KeiraRenderer/Sources/SceneFontRaster/) for
supported Latin text. It samples hinted masks with a half-texel offset
on each axis whose centered extent is odd. Negative bearings contribute
to the extent. A missing Latin glyph can use a system face while retaining
the primary baseline. The substitute also supplies the spaces immediately
following that glyph. For a supported, system-installed Arial face the
renderer samples the substitute through the same mask path. Only a bounded
read-only mapping of a regular file under `/System/Library/Fonts/` is
eligible. Core Text handles unavailable font data, wrapped paragraphs,
complex scripts and ligatures. Different system font versions can produce
different outlines and hinting on macOS and Windows.

Direct generic images in downscaled scenes retain validated, packaged
block-compressed mip levels, including cropped levels with padded source
rows. Animated frame UVs apply only to the original atlas. Intermediate
opacity passes sample the complete rendered frame. Explicit LOD reads
on default effect textures request mip levels and a mip-capable sampler.
Billboard shaders receive the full sprite width before centering their UVs.

Planar scenes without models can display up to 16 volumetric point lights
and spotlights in total. The renderer integrates the visible segment of each
light sphere up to the image plane. Volumes entirely behind that plane are
skipped before cookie loading. Apple GPUs composite the scattering in linear
light via framebuffer fetch. Other GPUs use additive blending. This approximation
does not trace shadow maps or model depth. The
`KEIRA_SCENE_VOLUMETRIC_LIGHTING` switch controls the pass.

Texture import flags in bits 20–23 describe the RGBA components exposed
through GLSL sampler metadata. Each imported component enables its declared
shader combo when the material supplies no explicit value. A Puppet
texture-space effect chain processes albedo, while the final skinned
material also binds its authored auxiliary textures and uses the mesh
tangent frame for normal mapping.

Looping sprite trails advance their texture sequence over the particle
lifetime, even when the texture provides a shorter animation duration.
Ordinary looping sprites retain the texture clock when the author omits
the sequence multiplier.

The particle `alphafade` operator uses positions on the normalized lifetime.
`fadeintime` ends the rise from zero alpha and `fadeouttime` starts the fall
back to zero. Both default to 0.5. This applies to sprites, trails, ropes,
and emitted child particles, including alpha-driven refraction.
When the two ramps overlap, exported particles combine the two floating
point samples with a bitwise OR. This can briefly exceed full opacity.
Sprites project pitch and yaw onto the image plane. Refractive sprites
use each particle's atlas frame for both the color and normal maps. Packed
normals use alpha and green for displacement and red for coverage.

Material bindings through a render-target alias use a transparent-black
border for out-of-range texels. A direct binding to the same target keeps
its normal addressing mode.

Point, spot, and other scene lights sample their authored origin and color
keyframes before hierarchy evaluation and uniform packing. Relative position
tracks add their offset to the authored origin. Color tracks use absolute
values by default, and channels without keys retain their authored value.

Exported layer position, angle and scale animations require all three
channel arrays. An empty array sets the component to zero. Omitting
one array leaves the whole transform at its authored value. Coordinates
are absolute unless the animation contains the `relative` key. The Windows
player treats even an explicit `false` as an offset request.

The keyframe evaluator treats a Bézier handle's X value as a fraction of
half its segment's duration. Its Y value is an offset in the property's
units. A zero-slope handle with X = 1 reaches halfway to the adjacent key.
An absent or disabled handle stays on its key. An exported channel's
boolean `step` belongs to the arriving key. It holds the preceding value
until one authored frame before arrival, then interpolates linearly over
the final frame. The timeline's FPS controls that interval independently
of the display refresh rate.

Multiline text uses the font's own line metrics for measurement and drawing,
including leading once per line.

The original four-light image shader receives centered Y-up positions
and packed color arrays for both loose uniforms and uniform blocks.

Direct full-scene effects sampling the current framebuffer use authored
scene texels. Named downsampling passes keep the backing grid. Precise blur retains the same grid through its intermediate pass. At lower presentation resolutions the backing textures stay small,
and the sampling offsets still follow the authored canvas dimensions.

The light-cookie alias binds the authored mask of the active spot light.
An enabled spot with no mask name uses the stock flashlight cookie. The
alias resolves independently of the shadow atlas.

The loader follows each image effect's authored pass order to identify
declared targets that are read before they are first written and then
written by that same effect. Unique and stock motion-blur targets use
per-effect history allocations. Other targets retain their existing shared
names. Their initial contents are transparent. History
persists across frames and resets when the allocation changes. A pass
sampling its destination reads a snapshot, and write-before-read scratch
targets retain their existing handling.

Repeatable visual comparisons should use [Scene renderer A/B testing](SCENE_AB_TESTING.md)
and [Scene render diagnostics](SCENE_RENDER_DIAGNOSTICS.md). The favorite corpus
audit remains documented in [FAVORITE_CORPUS_AUDIT.md](scene-provider/FAVORITE_CORPUS_AUDIT.md).

Known architectural limits:

- each Scene display intentionally uses a separate provider; only the primary provider publishes a native wallpaper IOSurface;
- incomplete SceneScript and specialized shader compatibility;
- renderer-owned system-audio capture instead of host-fed spectrum frames;
- topology, scaling, and quality changes rebuild affected providers rather than mutating live Metal graphs;
- an unsandboxed helper because JavaScriptCore JIT, system audio, pointer input,
  user assets and IOSurface requirements have not yet been reduced to a proven
  sandbox profile.

See the [component guide](SCENE_RENDERER_COMPONENT.md) and [licensing](../LICENSING.md) for source boundaries.

### Stock effects and particle instances

The MIT provider resolves known editor labels and numeric bindings before
selecting fixed rendering passes. Blend transforms use the original image
dimensions for pixel offsets. A gradient blend can reference another layer
through the validated scene graph. Blur and Cursor Ripple also accept a
reference to their own input in the corresponding stock sampler slot.

Iris tracks share one gaze offset per layer. Each beat combines a common
movement with separate horizontal and vertical phases, including at time
zero. Twirl takes a top-origin center, an ellipse orientation in radians
and a phase in turns. Its default angular displacement grows with distance
from the center and fades through the feather band. Foliage Sway and Pulse
read independent noise channels before opacity can affect interpolation.

Depth Parallax uses the smoothed camera position with mouse influence and
camera shake. Rotated and mirrored image layers project the two screen
directions into texture space and normalize each direction independently.
An absent depth texture places the artwork at the far plane.
The opacity mask controls the distance along the viewing ray, so even a
masked background retains the camera translation. Flat artwork preserves
fractional placement through the final mip sample.

[Spin](https://docs.wallpaperengine.io/en/scene/effects/effect/spin.html)
uses radians per second for speed and fractions of a turn for phase. The
ellipse angle changes the orientation of the rotation area. Current Color
Pulse exports start at the low end of a cosine cycle. Earlier shader pairs
start at the rising midpoint and the oldest use a faster noise texture.
The renderer identifies these versions by digest and runs fixed Metal code.
Audio Pulse and audio Shake replace the oscillator with an inclusive range
of the 16 stereo bands. Shake applies the response to the signed offset
after squaring the authored amplitude. The host supplies a silent signal when audio is
unavailable. Supported Simple Audio Bars retain their authored minimum
height even without samples. Centered stereo bars draw each side separately.

Timeline channels may have strictly ordered keys before frame zero
when at least one key is at or after zero. The lead-in affects the first
visible sample. An image that references a missing, unused puppet may
render its local material if the descriptor has no other geometry and
the layer has no animation bindings. Invalid rigs still fail validation.

Flat images with depth testing and writing disabled can share a mesh
pass across a transform hierarchy when earlier depth values cannot reach
a later draw. Dense scenes also account for effects released when a mesh
batch finishes. Geometry, draw passes, live effects and pixel allocations
remain bounded. A shifted child particle index is accepted only for
neutral control points without overrides.

The localized audio bar layout also works when an exporter substitutes
underscores for both filenames. Keira matches the complete parameter set
and resolution flag. Procedural Noise can use a local coverage mask in
sampler 1 alongside a validated layer reference in sampler 3.

For the recognized coastal shader set, fixed programs animate clouds,
water, reflections and droplets using the original canvas coordinates. Keira
composites the eye textures and reads the clock atlas locally. When saved
bindings are allowed, the matching oversized rig controller uses its saved
pose. The custom bone animation remains unsupported. The
controller and shader sources are matched by digest and never executed.

X-ray uses the pointer projected onto the effect layer. Its size is the
diameter in units of the layer width. A flat fill with a painted opacity
or tint mask keeps the mask's spatial resolution within the layer budget.
SDR video textures use the same sRGB working input as ordinary artwork
before grading and bloom. Explicit HDR, wide-gamut, ICC and custom gamma
metadata retain the decoder's color interpretation.

[Color Key](https://docs.wallpaperengine.io/en/scene/effects/effect/colorkey.html)
compares straight RGB channels. Write alpha specifies the fraction of
matched opacity that remains. Zero removes the selected color. New editor
presets use zero. Existing projects keep their explicit values, so a
previously created Keira preset with alpha one will now leave the color
visible. Invert swaps the matched area and Flatten darkens semitransparent edges.

Text layers share the authored row limit between explicit breaks and soft
wraps. They only draw a requested ellipsis when truncating text. Instance
texture overrides on solid image layers can supply idle media artwork.
The [SceneScript guide](../KeiraRenderer/SCENESCRIPT.md) describes available
metadata and click handlers. Preview button edges are queued between frames.
The provider inverts the image placement for hit testing while preserving
the raw screen position for scripts.

[Shine](https://docs.wallpaperengine.io/en/scene/effects/effect/shine.html)
supports up to 16 spokes and quality settings of 4, 8, 15 or 30 samples
per spoke. The five-pass version keeps color and coverage in separate
channels, gates coverage with noise, tints each cast before clipping and
applies the selected blur kernel. Additive rays blend the clamped highlight
through their coverage. Packed emission on lit generic images sets a
minimum light level. Two-channel image normals reconstruct the facing axis.
The loose single-pass version uses the source matte. God Rays supports
30 or 50 samples along the casting direction. Both stock ray effects
include a zero-weight endpoint, so a 30-sample cast spans 29 intervals.
Noise animation and the brightness of overlapping rays still need
comparison across more scenes.

On lit image planes the layer and material opacity enter the five-pass
Shine threshold together. Small inputs keep native texels within the
shared detail budget. Text padding surrounds the raster with transparent
pixels before filtering. An additive ray in this margin contributes only
its emitted color and coverage. When an unmasked, fixed two-axis Precise
Blur with at least one texel of spacing precedes Shine on text, the final
placement samples that filtered result directly to preserve thin strokes.

[Adjustable compositions](https://docs.wallpaperengine.io/en/scene/effects/introduction.html)
can filter a local rectangle of the painted scene, including adjacent
flat image children. Capture and placement use inverse transforms so
the same rectangle controls clipping, scroll, masks and perspective.
If the rectangle extends beyond the viewport, the mask still spans
the entire rectangle. The copied SDR backdrop clips overbright channels
before local effects darken the image. HDR and linear scenes retain them.
Groups across a depth or framebuffer boundary, nested groups and
effects that need another live canvas still use the existing paths.
Projected procedural clouds use a bounded noise field with up to ten
octaves, optional cellular detail, perspective and depth fade. The field
is an approximation and its patterns can differ from the original.

For Full Composition layers, Water Ripple and Water Waves sample their
masks in the original projection, even when Fill crops the sides or
top and bottom. Parallax moves the painted scene under those masks.
On a still image, a Water Ripple normal map displaces the sample before
downscaling. The renderer uses the finest source grid that fits the
shared warp budget. Filtering pairs of source texels before computing
this offset can erase the highlights on moving water.

An image layer's paint opacity applies to the image itself. Children follow
its transforms, visibility and enclosing group fades. A faded record shadow,
for example, can position a disc without dimming the disc a second time.

Lit image planes with effects use the physical texture page to locate the
pivot when a block-compressed image has small alignment margins. The
logical artwork stays cropped to the top left. Selecting a smaller mip
keeps the same placement. Ordinary images, meshes and puppets keep their
own pivots. For fractional placement near native size, the Metal compositor
uses cubic interpolation on opaque effect detail and linear coverage at
transparent boundaries.

Color Grading applies brightness before contrast, which pivots around
mid-gray in display RGB. Opacity scales both the adjustment and its blend
with the original color. Source coverage further limits the correction.
Display gamma follows the adjustment.

Chromatic Aberration supports expansion, directional, radial and barrel
offsets and all three channel pairs. Centers and angles use the layer's
top-left coordinate system. The effect preserves the source matte.
Film Grain combines two moving noise fields, applies the exponent, then
uses the selected blend mode (soft light by default). Fused and standalone
passes use the same mask and blending calculation.

[Local Contrast](https://docs.wallpaperengine.io/en/scene/effects/effect/localcontrast.html)
uses a quarter-size image and two Gaussian passes. Its final pass adds
per-channel or luminance detail through the authored mask. The older
Water Waves perspective control varies displacement along the wave axis.
A four-corner projection takes precedence. When a displaced pixel spans
more than two source texels, the renderer filters four neighboring samples
to reduce shimmer in fine lines. A single masked water wave instead uses
one bilinear lookup on both sides of its mask. Foliage warps fade the
extra filtering at the boundary with stationary artwork.

An additive reflection limits highlights before applying its opacity mask.
When a wave follows a reflection in a combined pass, it displaces the
source and its mask together to preserve fine reflected lines. Layers
with caustic lighting followed by motion share the optional texture
budget so small foreground details can keep a finer working grid.

[Cloud Motion](https://docs.wallpaperengine.io/en/scene/effects/effect/cloudmotion.html),
caustics and parallel light shafts preserve the data channels of packed noise
fields. Water Flow supports older phase layouts. The Water Overlay wave
timing and Glitter pattern are approximations. Shimmer scrolls a gradient
along the authored direction, with its repeat interval set by scale and delay.
Depth Shimmer
requires a depth texture. The fixed fluid solver accepts one point or one
line emitter with bounded settings. General framebuffer graphs remain
unsupported. The [effect catalog](https://docs.wallpaperengine.io/en/scene/effects/overview.html)
describes the controls available to authors. A successful preview checks
loading and drawing only.

Particle instances resolve local and world-space control point overrides
for emission and supported operators. Pointer locks take precedence over
instance positions. For pointer attraction and repulsion, root emitters
retain up to 256 local observations. Ordinary sprites carry each live
particle's position and velocity forward between frames so an old cursor
sample leaving the history cannot rewrite its flight. Ropes, velocity remaps,
control-point emitters and sequence initializers still evaluate motion from
birth. A seek, input gap or viewport change resets the history. Shared child
instances still use the latest pointer. Sprite trails include the instantaneous
velocity of turbulence when choosing length and orientation.
A one-axis sphere emitter preserves the sampled distance
on either side of its origin. Compare repeated runs for fog and lighting
effects that sample random initializers. Frame comparisons also depend on
the reference resolution, timing, input path and recording format.

## Remaining production work

- a documented provenance/similarity audit for inherited parser code;
- a protocol-v2 fully headless renderer with host-owned IOSurface presentation;
- host-owned per-display IOSurface presentation;
- host-fed audio spectrum and pointer input;
- golden-image, GPU/memory, sleep/wake and broad corpus tests;
- release signing, notarization, and corresponding-source publication.

Application wallpapers remain outside this boundary and are never executed.
