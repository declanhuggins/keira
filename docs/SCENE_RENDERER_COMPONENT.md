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
| Scripts | Opt-in [restricted interpreter and path controls](../KeiraRenderer/SCENESCRIPT.md), local functions, counted loops, vector math, project defaults and live overrides, time, pointer and audio inputs | General JavaScript, imports, cross-layer events, click handling and unsupported APIs |
| Display | Screen-paced animation, fixed render scales and adaptive scaling, dormant static scenes, preview, export and token-checked native IOSurface publication | Screen transitions, real Lock Screen attachment, sleep, HDR displays, quality settings across GPU families |
| Protocol | Live project changes, rollback on rejected loads, property and presentation controls, volume, optional asynchronous first-frame PNGs, pause, parent exit and control-pipe EOF | Real project switching under pressure and cold-start measurements |

The host supplies overrides on top of scalar defaults in the project's
`general.properties`. Clearing overrides restores those defaults. Ordinary
2D SDR scenes use encoded sRGB interpolation and alpha blending. Models and
HDR scenes use linear color. Plain enlarged RGBA TEX layers can wrap samples
at their edges. Padded textures and sprite atlases stay isolated. Fit previews
preserve transparent margins. Desktop windows keep a black backing.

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

For model-only projects with no orthographic canvas, an authored eye, center
and up vector can define a world-space camera. Up to eight camera paths,
64 shots and 512 keys can be sampled with cuts and linear interpolation.
Mixed image scenes, skinned models and explicit orthographic projects keep
their scene-space projection.

The image and text compositors support 32 numbered layer blend modes.
They apply color operations to unassociated RGB, then combine coverage in
premultiplied form. The fluid solver supports a single emitter with static
inputs, a grid of up to 256 × 256, nine pressure iterations per fixed 30 Hz
step and at most eight warmup or catch-up steps per draw. The fixed fluid
layout accepts 18 validated records. Other effects keep their existing limits.
The solver, noise remapping, lighting, particle timing and camera interpolation
can differ from the authored preview.

Water ripples accept either sampler order when the built-in normal map is
identified. The legacy ripple scale setting also works. VHS uses a separate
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

Particle draws submit up to 4,096 instances at a time. The shared per-frame
limits are 65,536 simulated births, 2,097,152 simulation operations, 256
draw runs and 134,217,728 pixels of sprite coverage. Animated emission
uses sampled timing. Effects can fuse up to eight compatible operations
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
layers stay silent without an explicit play event. Oversized media, unknown
effects and unsupported shaders can still reject a project.

## Repeatable cross-provider comparison

For routine regression tests with a prior complete report, use its first
provider’s SHA-256 digests. This launches only the windowless MIT helper.
An unequal digest flags the case but cannot give a pixel error magnitude.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh build --configuration Release
python3 script/Tests/compare_renderer_frames.py \
  --recorded-reference /path/to/previous-comparison.json \
  --candidate .build/keira-renderer/Release/output/KEIRASceneRenderer.app \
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
  --candidate .build/keira-renderer/Release/output/KEIRASceneRenderer.app \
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
