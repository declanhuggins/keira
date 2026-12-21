# Property scripts and paths

The in-tree renderer accepts a limited subset of
[SceneScript](https://docs.wallpaperengine.io/en/scene/scenescript/reference.html)
on scalar, vector and text tracks. Examples include layer position, rotation, scale,
visibility, tint, opacity, path progress, and animated parameters of supported
effects. Script evaluation requires explicit SceneScript permission.
When permission is off, the provider can request a counted fallback pass.
It validates document complexity, script types, sizes and counts, then keeps
only each scripted property's serialized value. Missing values use the
property default. No script source is parsed or evaluated in this mode.
Without the fallback handler, a nonempty inline `script` fails loading.
When the provider requests saved values, cached files under `materials/`
use that fallback even when scene scripts are enabled. Each material contributes once to the count, even if several
layers use it. There is a separate scene-wide allowance of 64 disabled
material bindings. The material loader never executes scripts. Other asset
documents still reject them. An executable document allows at most 64 scripts, 16 KiB
per script and 128 KiB of script text altogether.

With saved values enabled, an export containing more than
128 objects can be split by literal visibility choices. Keira validates
each dormant option separately under the same script and layer limits.
Ordinary graphs, including any ancestors of sound layers, must fit the
128-object and 64-live-script budgets together. Dynamic visibility stays
in the graph. The whole export is limited to 512 records, 64 dormant groups,
8 MiB, 100,000 JSON nodes and 48 levels of nesting. Changing an option
reselects from the original immutable bytes. A rejected edit leaves playback
on the previous graph. The reported disabled count covers the selected graph
and cached material bindings. With script permission, supported bindings
on the selected layers still run, including clock, date and language changes.

Dense overlays have a separate controller and saved-value path. Consecutive references
to the same simple, explicitly sized image with shadows disabled count as
one model run. There can be at most 128 runs and other objects combined,
with at most 256 selected records. Each instance retains its own transform
and draw order. All layer IDs, ancestors, textures, effects and aggregate
memory limits are still checked. Meshes, puppets, custom programs and
framebuffer reads do not qualify for the run allowance.

### Instrument panels

A dense overlay can include one visibility controller larger than 16 KiB
with both `init` and `update`. The controller and its property programs must
all have saved values. With SceneScript enabled, a dedicated Swift parser
compiles the whole group before any handler runs. Unsupported syntax or a
binding outside the supported layer fields leaves the entire group on
saved values. In that case a bounded scan can recover literal defaults from
the first initialization helper. With permission off, only serialized
values are used.

The controller publishes before dependent layers, regardless of paint order.
The interpreter supports numeric and text controls, bounded helper calls,
conditionals, switch statements, counted loops, flat arrays, local and UTC
date components, vector edits, string slices and joins. It updates clocks,
calendars, console rows, indicators and audio displays. Angular controls use
degrees in scripts and convert back to the authored layer units. A rewind
resets the whole panel. Output, shared writes, button state, random state
and sound requests commit together at the end of a successful tick.

- With desktop interaction enabled the provider samples the left button
  and pointer at presentation time. A press and release inside the same
  eligible layer fires `cursorClick`. A drag out cancels a release outside.
  A click shorter than a frame may be missed. There is no event tap.
- Interactive previews take positions and button transitions only from
  their own host window. A press and release received together are
  delivered on successive frames at the original positions. Motion is
  coalesced. When more than eight transitions queue up, the oldest
  complete gesture is discarded.
- Sound commands target named, loaded sound layers. The host's existing
  pause, mute and volume policy applies. Registration of 16, 32 or 64
  audio bands cannot enable capture.
- A caller can supply a bounded `SceneMediaState` to `SceneComposition`
  for [media events](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/media.html).
  Panels start with media status disabled. The bundled desktop provider
  receives track labels, cover colors, playback state and timing only when SceneScript
  and **Share media metadata with Scene wallpapers** are enabled. The host
  stops delivery during pause and screen lock. Panels discard cached
  playlists when playback stops or sharing ends. Scripts cannot control
  players or fetch cover art.
  One literal non-ASCII metadata filter runs as a scalar comparison.
  Wallpaper patterns never enter a regular expression engine.

The dense group has at most 256 bindings, 64 KiB per source and 128 KiB
total. Each function has at most 2,048 tokens and 16 KiB. A module may
define 64 functions and 32 controls. Up to 128 names are shared between
programs. Private fields remain local. Flat arrays have at most 128 entries
and a 16 KiB value budget. Local state across modules has a 1 MiB budget
and shared state has a 256 KiB budget. The entire group shares the same
8,192-step and 12 ms execution limits as ordinary scenes.

The provider can retain a serialized value for an unsupported cursor or
media callback, layer lookup, texture animation lookup or string replacement
on selected layer and effect properties. This requires an explicit saved value.
A tint that starts by reading an unavailable vector component or directly
forwards a missing media color can retain its saved value. This includes
an absent palette producer when the script does nothing except forward
the same shared key in both `applyUserProperties` and `update`. A text queue
that depends entirely on missing media labels can also retain saved text.
A live writer or a script-defined alternate value keeps the binding active.
Saved controls on disabled effect passes and the inactive SDR or HDR bloom
branch count as skipped bindings. A property edit that activates a pass
rebuilds its bindings. A direct `thisScene.createLayer()` call requires a
mutable scene graph. When a saved binding is available at a supported site,
Keira retains it and counts the skipped script. Dynamically created copies
are absent.

Supported spectrum-driven particle rates integrate elapsed time with the
authored starting rate for warmup. A scripted count changes the frequency
of future births while preserving the ages of earlier particles. A separately animated count, an animated
rate or an unsupported rate script retains the saved value. These substitutions preserve user overrides and count toward the
reported skipped bindings.

Some audio analyzers use mutable history arrays. A numeric or nested array
literal or an unsupported indexed assignment can trigger the same counted
fallback. The parser stops at the unsupported construct and discards the
entire binding's program, including its initializers. Quoted examples and
comments do not trigger array fallback. The entire source still counts
toward the document and per-script byte limits. Reaching the token limit
before recognizing an unsupported construct fails loading. Ordinary syntax
errors and runtime failures still fail playback.

## Runtime

The renderer parses source once into a Swift expression tree. It exposes
specific math and vector operations, local variables, per-script globals,
conditionals, assignments, counted loops and script-local functions. A script
can read and write its own bound property through `thisLayer` or `thisObject`.
The interpreter has no JavaScript engine, JIT, dynamic function calls,
external module loader, file access, network, dynamic code evaluation or
object reflection. Unsupported
syntax fails during loading. Invalid operations and nonfinite property results
fail the frame before publishing any of that frame’s script values.

- [Initialization](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/init.html)
  runs once. [Update](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/update.html)
  receives the previous property value unless a numeric timeline supplies a
  new value for that frame. Seeking backward restarts script state.
- Named `shared` properties can hold numbers, booleans, vectors, text and
  undefined values. Scripts read earlier writes in binding order. The
  scene publishes the shared changes together with all property outputs,
  and discards them on a failed frame or rewind.
- [Scene lookups](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IScene.html)
  support `thisScene.getLayer` by zero-based index or editor name, with a
  string ID as fallback. `getLayerByID`, `getLayerCount` and `enumerateLayers()`
  use the selected graph. [Layer references](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILayer.html)
  support `getParent()` chains, `getChildren()`, name and authored size.
  Missing references use the interpreter's undefined value. Layer references
  cannot escape through `shared`.
- A controller can reveal another layer, move it or change its appearance.
  Writable fields include `visible`, `alpha`, `brightness`, `color`, `origin`,
  `scale`, `angles` in degrees, `parallaxDepth` and static label text.
  The interpreter checks for assignments before hidden layers are culled.
  An assignment to an animated track lasts one tick. A static value lasts
  until another assignment, a changed base value, graph reselection or
  rewind. Writes to a different property's own active script are unsupported.
  Reads see earlier staged writes, the latest committed script values
  and the current timeline samples. A failed tick discards all staged
  results. See the [controller tests](Tests/SceneDrawingTests/SceneScriptControllerTests.swift).
- [Light layers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILightLayer.html)
  expose the light type and `ILightLayer.TYPE_*` constants. Controllers
  can change intensity, radius, exponent, tube control point, spot cone
  angles, shadow and volumetric switches, density, scattering and volumetric
  exponent. Host quality limits still apply. `thisScene` supports clear,
  ambient and skylight colors, orthographic zoom, active camera shake
  parameters and reads of selected camera and bloom settings.
- A binding can assign its own
  [text alignment](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ITextLayer.html)
  via `thisLayer.horizontalalign` or `thisLayer.verticalalign`.
  When `limitwidth` is enabled, a `maxwidth` track can reflow a label.
  Core Text wraps at word and grapheme boundaries. Wrapped and explicit
  lines share the 64-line limit and existing raster size limits.
- [Texture animation](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ITextureAnimation.html)
  supports `thisLayer.getTextureAnimation()` on decoded atlas frames.
  Scripts can inspect `frameCount`, `duration` in seconds, `rate`, `getFrame()` and `isPlaying()`,
  select a zero-based frame with `setFrame()`, change speed, and call
  `play()`, `pause()`, `stop()` or `join()`. A local playback clock follows
  authored frame durations until it rejoins the shared clock. Rewinding
  resets private clocks. Frame indices must be valid integers and the
  absolute speed factor cannot exceed 1,000.
- [Sound layers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ISoundLayer.html)
  accept volume tracks, `play()`, `pause()`, `stop()` and `isPlaying()`.
  Each tick sends the last command for each of up to 16 validated layers.
  Playback still requires the host's desktop audio policy. `isPlaying()`
  reflects script intent and single-clip completion, independently of
  host mute or pause. Previews do not grant audio output.
- [Particle systems](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IParticleSystem.html)
  accept the same transport calls. Pausing suppresses new births while
  existing particles age. The renderer keeps up to 128 pause intervals
  per layer and suppresses births older than discarded history. Stopping
  clears the system and the next play starts at zero. Scripted rate changes,
  child systems and automatic completion can differ from the original.
- [User property changes](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/applyUserProperties.html)
  deliver all properties on startup and changed keys during live edits.
  The launch protocol supplies strings, so the renderer infers booleans,
  numbers and numeric vectors. Numeric-looking combo strings can lose their
  string type. [Editor controls](https://docs.wallpaperengine.io/en/scene/scenescript/tutorial/scriptproperties.html)
  support literal slider, checkbox, color, text and combo declarations and
  named overrides in a `scriptproperties` map. Saved fallback chains resolve
  the outermost available user property first, up to eight bindings deep.
- [Engine values](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IEngine.html)
  include elapsed time, frame duration, time of day, authored canvas and output
  resolution. `resizeScreen` receives the new resolution on changes.
  The object/property form of `engine.animate` accepts a scalar or vector
  target for the current binding, an optional start value, a duration and
  delay in seconds or milliseconds, and linear or quadratic easing. A newer
  animation replaces the existing one. Callbacks and cancellation handles
  for animations are unsupported.
- [Engine timers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IEngine.html)
  use playback time in milliseconds. `engine.setTimeout` accepts an optional
  delay and `engine.setInterval` requires a delay. A nonpositive interval
  returns an empty handle. Callbacks can be named zero-argument helpers or
  `() => { ... }` blocks. Locals are captured by value. Call the variable
  that received the timer handle to cancel it. Timers run before the next
  due update and coalesce missed intervals into one callback per tick.
  A rewind discards all timers. A failed frame rolls back timer changes.
  Each binding can retain up to 16 timers with at most 32 captured
  variables each. A callback may schedule one further level of timeouts
  with positive literal delays. A parameterless `init` consisting only of
  a positive literal timeout may rearm itself from that timer chain.
  No callback runs in the tick that schedules it. Top-level scheduling,
  nested intervals and synchronous recursion are unsupported.
- Numeric timelines accept both a common keyframe list and independent
  exported `c0` through `c3` channels with `options`. The latter support
  length, frame rate, start paused, single, loop, mirror and loop wrapping.
  Unkeyed channels retain the authored value. Cubic timing handles use an
  approximation with normalized horizontal reach and vertical offsets.
  Automatic curve shaping and synchronization with linked tracks remain
  unverified. Timing metadata without keys retains the static value.
- [Time of day timelines](https://docs.wallpaperengine.io/en/scene/timeline/modes.html)
  use the local wall clock independently of playback speed and script
  permission. The `time_of_day` and `timeofday` modes map the full timeline
  to midnight through midnight. All tracks and `engine.timeOfDay` share
  one clock reading per frame.
- [Pointer coordinates](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IInput.html)
  use a top-left screen origin and a bottom-left world origin with centered
  aspect fill. Missing input uses the center for position queries without
  synthesizing hover events. The [cursor handlers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/cursor.html)
  `cursorEnter`, `cursorMove`, `cursorLeave`, `cursorDown`, `cursorUp` and
  `cursorClick` use rectangular 2D image and text bounds, including
  transparent pixels. Turning off `solid` suppresses hits. A pressed layer
  captures moves outside its bounds until release. Both the pressed layer
  and the layer under the pointer at release receive `cursorUp`. A press and
  release over the same layer also triggers `cursorClick` after `cursorUp`.
  Scripts can poll `input.cursorLeftDown` without registering a handler.
  It returns false without pointer input. Arithmetic involving an unset
  timer produces a nonnumeric result. Ordering comparisons with that
  result are false and it cannot be published as a property.
  The provider reverses its fit rectangle, zoom,
  pan and horizontal flip before hit testing. Frames positioned by the
  native extension skip the provider's free framing. Model and bone hits
  remain unsupported.
- A top-level `engine.registerAudioBuffers` declaration requests
  [audio bands](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/AudioBuffers.html).
  The interpreter only receives host-provided values. Without separate audio
  permission the bands are silent. The host supplies 64 bands per channel,
  left followed by right. For 16 or 32 bands each channel takes the peak of
  each group of adjacent bins. The average channel then mixes left and right.

## Functions, loops and values

- `var` belongs to the script, function or callback that declares it. Its
  name is available from entry, and its initializer runs only when reached.
  Redeclaring a parameter with `var` reuses the parameter. A declaration
  without an initializer preserves its value. `let` and `const` stay local
  to their block.
- Namespace imports resolve to three fixed Swift implementations. [WEMath](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEMath.html)
  provides angle conversion constants, mixing and smooth steps. [WEColor](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEColor.html)
  converts between RGB and HSV and scales RGB between normalized and byte
  ranges. [WEVector](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEVector.html)
  converts degrees to a 2D direction and back. The zero vector yields zero
  degrees. Imports cannot resolve paths, URLs or other module names.
- Bounded literal lists support selected `forEach` callbacks. The interpreter
  also handles assignment expressions, text indexing, `typeof` and a limited
  `instanceof String` check. See the [feature map](../docs/SCENE_FEATURE_COVERAGE.md)
  for remaining API gaps.

- Empty numeric lists support up to 64 values appended with `push`.
  Audio smoothers can update existing elements by bounded loop index,
  test `Array.isArray` and sum a list with a simple addition reducer.
  [Buffer tests](Tests/SceneDrawingTests/SceneScriptBufferTests.swift)
  cover rewinding, size limits and unsupported writes.
- Direct calls can refer to a named top-level helper declared
  anywhere in the same script. The [resize event guide](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/resizeScreen.html)
  shows this pattern. Helpers see their parameters, their own locals and the
  script globals. Arguments are passed by value. Helpers may declare literal defaults and a bounded rest parameter.
  Required arguments must be present. The loader rejects synchronous cycles,
  missing targets and direct calls to exported handlers outside the timer
  restart described above. `console.log` evaluates its arguments without
  writing wallpaper or user data to the host log.
- Counted `for` loops accept one integer `let` or `var` counter, a comparison
  of that counter with a bound, and a unit step toward the bound. For example,
  `for (let i = 0; i < bands.length; i++)` can accumulate audio levels. The
  interpreter owns the counter. Reassigning it fails the frame. String
  padding loops using `while (text.length < bound)` or `<=` have the same
  iteration and frame limits. Both forms support `break`, `continue`
  and early return. Unrestricted loops are unsupported.
- A `switch` accepts up to 64 clauses with literal scalar labels and one
  optional default. It uses strict equality and permits fallthrough.
- [Vec2](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/Vec2.html),
  [Vec3](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/Vec3.html)
  and [Vec4](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/Vec4.html)
  support constructors from numbers, numeric strings and vectors, component
  math, comparisons, interpolation, lengths, dot products, projection and
  reflection. Vec2 includes rotation and perpendicular vectors. Vec3 includes
  spherical coordinates, cross products and refraction. Vector angles are in
  degrees. Normalizing a zero vector returns zero to preserve finite output.
  Ordered `{x, y}`, `{x, y, z}` or `{x, y, z, w}` field lists with explicit
  values can supply vectors, including HSV input to `WEColor`.
- A single-item string array can supply a date separator during concatenation.
- A comment-only script or one containing only the editor's string
  `__workshopId` declaration leaves the authored property unchanged.
  Another controller can still write the property.
- [Clock scripts](https://docs.wallpaperengine.io/en/scene/scenescript/tutorial/basics.html)
  can use `Date.now()` and `new Date()` with `getTime()`, `getHours()`,
  `getMinutes()`, `getSeconds()`, `getMilliseconds()`, `getDay()`, `getDate()`,
  `getMonth()` and `getFullYear()`. Their UTC variants, `getTimezoneOffset()`
  and the single-year `date.setUTCFullYear(year)` statement support
  countdowns. A constructor accepts epoch milliseconds, numeric local
  calendar components starting with year and zero-based month, or
  `YYYY-MM-DD` and `YYYY-MM-DDTHH:mm:ss` strings. Date-only values and
  timestamps ending in `Z` use UTC. Comparisons and subtraction use
  elapsed milliseconds. Text bindings accept a string or scalar
  return value. Clock formatting supports concatenation, `toString()`,
  `slice()`, `substring()`, a first literal match with `replace()` and fixed
  literal arrays of up to 64 labels. The parser also recognizes
  `new Array(length)` immediately followed by a literal string assignment
  to each slot exactly once.
  Regular expressions and locale formatting are unsupported.
  `Math.random()` uses a deterministic sequence for each binding and restarts
  on rewind.

- Ordinary text bindings can use `mediaPropertiesChanged` for direct
  assignments of `title`, `artist`, `albumTitle` and `albumArtist`.
  `mediaStatusChanged`, `mediaPlaybackChanged` and `mediaTimelineChanged`
  can cache scalar fields or drive visibility with playback comparisons.
  This includes `MediaPlaybackEvent` constants and progress as position
  divided by duration. A track without a known duration has no timeline.
  The evaluator clears labels when metadata is removed. The same desktop
  opt-in applies. The host reads the player and sends validated data without
  granting scripts access to media controls.
- Ordinary bindings can use `mediaThumbnailChanged` for track transitions
  and palette changes. `hasThumbnail` indicates an available palette from
  embedded artwork. Scripts can read `primaryColor`, `secondaryColor`,
  `tertiaryColor`, `textColor` and `highContrastColor` as normalized RGB
  vectors. A script may select a palette field with an indexed name
  such as `event[key]`. A missing palette supplies zero vectors. No album image or
  playback controls cross the pipe.
- `thisObject.getAnimation()` and `thisLayer.getAnimation()` control the
  current property's authored timeline. The layer method also accepts
  the current property's name or its animation name.
  `play()` starts it from the beginning or resumes a pause.
  `pause()` holds the sample and `stop()` returns to the first key.
  Track clocks use scene time, including for `startpaused` timelines.
  A media callback may trigger its own timeline and reset the opacity
  of an animated sibling property on the same layer. Playback visibility
  takes effect before these callbacks. Rewinding resets local clocks.

## Resource limits

Outside the dense controller path, each scene can run 64 script bindings and 128 KiB of source. A script can
contain 16 KiB, 2,048 tokens and 32 editor controls. Text values are limited
to 4,096 UTF-8 bytes. A scene can store 128 shared properties. Each timeline
can contain up to 4,096 keys across its channels. Parsing limits conditional
nesting to 12 levels, expression nesting to 24, and each expression to 64
nodes. Up to 32 helpers can each accept eight parameters. The longest call
chain is eight helpers. Active statements and expressions share a 64-level
stack. Each loop runs at most 128 iterations. Every binding, helper and loop
shares the same 8,192-step frame budget. The interpreter checks a 12 ms
deadline every 32 steps. If a running scene misses one wall-clock deadline
at the same output size, the renderer discards that tick's staged writes
and retains the last complete script state. The next tick has to succeed.
Startup, property replacement, resize, rewind and instruction limit errors
still fail immediately.

## Following paths

A layer can follow a parent path by normalized distance using
[`pathfollow`, `pathprogress` and `pathalign`](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILayer.html).
The child origin offsets the sampled point. Alignment adds the projected
tangent angle to the child’s Z rotation. Each path builds a shared length table
using one chord per straight segment and 48 per cubic. Animated points and
handles refresh the table once per sample time.

The [public path guide](https://docs.wallpaperengine.io/en/scene/paths/introduction.html)
describes behavior but leaves the serialized point schema unspecified.
The following conventions are covered by generated fixtures. They need
verification with authorized exports.

- A `path` object contains `points` and an optional `closed` flag. Points can
  be numeric vectors or objects containing `position`.
- `handlein` and `handleout` are relative offsets. `controlin` and
  `controlout` are absolute in parent-local coordinates. Explicit
  `handles: "auto"` uses the neighboring points to estimate tangents.
- Limits are 256 points per path, 2,048 per scene and 512 across animated
  paths. Progress clamps to the range 0–1. Following a non-parent path,
  deforming a layer along a path, and a shared point timeline are unsupported.

Run the generated fixtures from the repository root with
`swift test --package-path KeiraRenderer --filter 'SceneScript|ScenePath|SceneBinding'`.
