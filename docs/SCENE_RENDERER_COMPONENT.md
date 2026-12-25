# Scene renderer architecture

[KeiraRenderer](../KeiraRenderer/) reads the project, evaluates layers and draws them with Metal and Core Image. The [Mac host](ARCHITECTURE.md#scene-playback) owns selection, playback policy, previews and exports. SceneScript, audio response and Now Playing access have separate permissions.

## Standalone playback

Project files take precedence. With no shared asset directory, the built-in renderer generates a limited set of textures, particle shapes and noise patterns. It can also draw clocks and substitute local fonts. Shapes, lettering and motion may differ from the originals. Other projects still need [shared assets](STEAM_DOWNLOADS.md#shared-scene-assets). Keira does not bundle Wallpaper Engine textures or fonts.

## Presentation and memory

During a live switch, the helper prepares one replacement at a time. The current Scene stays visible until the replacement can present its first frame.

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

## Media and permissions

The host supplies frequency amplitudes over a pipe when the user enables audio response. The helper has no system audio capture, microphone or JIT entitlement. SceneScript and Now Playing access have separate controls. The [Lock Screen bridge](SCENE_LOCKSCREEN_BRIDGE.md) uses IOSurface identifiers with local visibility.
