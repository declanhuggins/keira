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
An executable document allows at most 64 scripts, 16 KiB per script and
128 KiB of script text altogether.

With SceneScript enabled, ordinary image layers can animate first-pass
`constantshadervalues` color and alpha in generic image and supported
scrolling tint materials under `materials/`. The renderer shares one
binding per material path and field across all copies, including generated
images. On a small solid white texture, scrolling has no visible effect.
Generated bars can apply the live tint and opacity directly. These
bindings run with the scene's script budget. They can use
`init`, `update`, `applyUserProperties`, the scene clock, math, editor
controls and permitted audio samples. They cannot address a layer, handle
input, start timers or access `shared` or `localStorage`. See the
[material tests](Tests/SceneDrawingTests/SceneMaterialScriptTests.swift).
The cache accepts at most 64 material scripts in total. When the provider
requests saved values, unsupported material bindings keep their serialized
value and contribute once to the disabled count. Other asset documents
still reject scripts.

With live scripts or saved values enabled, an export containing more than
128 objects can be split by literal visibility choices. Keira validates
each dormant option separately under the same script and layer limits.
Ordinary graphs, including any ancestors of sound layers, must fit the
128-object and 64-live-script budgets together. Dynamic visibility stays
in the graph. The whole export is limited to 512 records, 64 dormant groups,
8 MiB, 100,000 JSON nodes and 48 levels of nesting. Changing an option
reselects from the original immutable bytes. A rejected edit leaves playback
on the previous graph. The reported disabled count covers the selected graph
and material bindings referenced by that graph. With script permission, supported bindings
on the selected layers still run, including clock, date and language changes.

Dense overlays have a separate controller and saved-value path. Repeated
instances of a simple image model can share one slot even when other
layers intervene. Each must have an explicit size and disabled shadows.
Flat image planes may have up to four independent surface effects.
The renderer accepts up to 128 models and other objects combined, and
up to 256 selected records. Sound-only records have a separate 16-layer
limit. Plain passthrough parents that only position mesh children need
no drawing surface. Each instance keeps its own transform and paint order.
Layer IDs, ancestors, textures, effect costs and aggregate memory are still checked.
Puppets, perspective geometry, custom programs and framebuffer reads
do not qualify.

Compact scenes with unique nonnegative layer IDs can also exceed the
64 live binding limit. With saved values allowed, the entire group can
use its exported values if every binding has one. This preserves native
timelines and effects. Scripts outside a recognized overlay stay off as
a group. The table is limited to 256 bindings, 16 KiB per script and
128 KiB total. Strict loading still rejects excess bindings.

### Instrument panels

A dense overlay can include one visibility controller larger than 16 KiB
with both `init` and `update`. The controller and its property programs must
all have saved values. With SceneScript enabled, a dedicated Swift parser
compiles the whole group before any handler runs. Unsupported syntax or a
binding outside the supported layer fields rejects the group in strict
mode. With saved values enabled, the group can keep its saved values
and a bounded scan can recover literal defaults from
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
depends on a skipped media producer can retain its saved value.
A direct assignment of a shared palette to the current color or of a
shared slider to a sound's gain waits for a defined value. The script
continues running and accepts later changes including a gain of zero.
A text queue that depends entirely on missing media labels can also
retain saved text.
A live writer or a script-defined alternate value keeps the binding active.
Scripts on hidden effect passes still receive media events, evaluate
and publish shared values. The renderer excludes those passes from drawing
and shader fusion until enabled. Both the SDR and HDR bloom strength
and threshold scripts run when SceneScript is
enabled. The active bloom mode selects which pair affects the image.
Scene scripts can access `bloomstrength`, `bloomthreshold`, `bloomhdrstrength`,
`bloomhdrthreshold` and `bloomtint` independently through `thisScene`.

An image visibility script can create a fixed series of images during
`init`. The renderer reserves the images when building the graph and
executes the script with independent layer handles. The creation loop must
start at one, increment by one, and stop before a literal or unshadowed
global numeric `const` of at most 64. Each iteration calls
`thisScene.createLayer('models/…json')` and
`thisScene.sortLayer` at the original `getLayerIndex(thisLayer)`. Repeated
insertion places the newest image behind earlier images. The loop may set
fixed properties and append the handle to a bounded array. Subsequent
loops can position, align, color and animate the images using live controls
and spectrum samples. All images count toward the scene and drawing limits.
Fixed initialization loops can also copy an image or a named image's
initial configuration. Copied images retain their own transforms, effects
and controls. Recursive copies are rejected.

A text initializer can create a separate caption with literal text, color,
alpha and perspective, inheriting the source font and point size. The
initializer can place this layer behind its owner with `sortLayer`.
A clock can then update its shadow's text, transform and visibility on
each frame. Both captions consume the ordinary text and drawing budgets.

For mouse effects, a global `engine.registerAsset` declaration can register
a literal `particles/…json` in the scene archive. An image visibility script
can use the handle with `createLayer`, set the particle origin and size,
sort it and call `destroyLayer` on a later tick. Up to eight definitions and
32 live instances share the frame's particle and drawing budgets. Each
instance has a separate start time. Failed ticks publish no changes to
the particle list. Rewinding clears the list. General model creation and
arbitrary graph mutations remain unsupported. See the [dynamic layer
tests](Tests/SceneDrawingTests/SceneScriptDynamicTests.swift).

A diagnostic `try` block can recover from reading a common property of a
missing layer by literal name or ID. Its `catch` must contain only
`console.error` with literal strings or the caught variable.
No diagnostic text leaves the interpreter. Invalid values, malformed arguments, unsupported properties,
and budget errors still propagate.

Supported spectrum-driven particle rates integrate elapsed time with the
authored starting rate for warmup. A scripted count changes the frequency
of future births while preserving the ages of earlier particles. A separately animated count, an animated
rate or an unsupported rate script retains the saved value. These substitutions preserve user overrides and count toward the
reported skipped bindings.

Audio analyzers can maintain bounded numeric histories by frequency band.
Unsupported array shapes and assignments can trigger a counted fallback
when saved values are enabled. The entire source still counts toward the
document and per-script byte limits. Reaching the token limit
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
- `engine.openUserShortcut(key)` is restricted to `cursorClick`, `cursorDown`
  and `cursorUp`. Keira has no user-assigned system shortcut targets, so the
  call returns `false`. A project cannot grant permission to launch files,
  run commands or open URLs.
- Named `shared` properties can hold numbers, booleans, vectors, text,
  undefined values and bounded lists of layer handles. A controller can
  expose a named zero-argument helper to another binding. Up to 16 such
  requests run at the end of each tick. Scripts read earlier writes in binding order. The
  scene publishes the shared changes together with all property outputs,
  and discards them on a failed frame or rewind.
- Playlist controllers can collect named layers, change their click targets,
  control sound playback and gain, and display track metadata. A literal
  word-wrapping pattern can split a title at whitespace within a width of
  1 to 100 characters. It uses a bounded scanner.
  If an update reads the first layer's opacity from an empty list filtered
  by name and visibility, the interpreter stops that callback at the invalid
  read. Earlier writes stand. `SceneComposition.interruptedScriptHandlerCount`
  tracks affected handlers separately from saved-value substitutions. An
  edit to a matching layer's authored visibility rebuilds the selection.
- `localStorage.get(key)` and `localStorage.set(key, value)` expose a
  separate in-memory namespace for the current scene session. Only primitive
  values and vectors persist here. Missing keys return
  `undefined`. A rewind or a fresh scene clears this storage. It never
  reads or writes files.
- [Scene lookups](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IScene.html)
  support `thisScene.getLayer` by zero-based index or editor name, with a
  string ID as fallback. `getLayerByID`, `getLayerCount` and `enumerateLayers()`
  use the selected graph. A bounded `enumerateLayers().map(...).forEach(...)`
  can select layers with `item.name.startsWith("prefix") ? item : null`.
  The prefix is literal and case-sensitive. The loop visits up to 128
  entries and preserves the indices of nonmatching entries.
  [Layer references](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/ILayer.html)
  support `getParent()` chains, `getChildren()`, name and authored size.
  `getTransformMatrix().m` returns the column-major world matrix built from
  layer and parent origins, rotations and scales, including staged writes.
  Entries 12 through 14 give the world position. Camera, parallax, path
  following and puppet offsets are excluded.
  Missing references use the interpreter's undefined value. Layer references
  cannot escape through `shared`.
- A controller can reveal another layer, move it or change its appearance.
  Writable fields include `visible`, `alpha` (also `opacity`), `brightness`, `color`, `origin`,
  `scale`, `angles` in degrees, `parallaxDepth` and static label text.
  The interpreter checks for assignments before hidden layers are culled.
  A global alias assigned once from a literal layer name can target that
  layer alone. Ambiguous aliases keep all potential targets writable.
  An assignment to an animated track lasts one tick. A static value lasts
  until another assignment, a changed base value, graph reselection or
  rewind. An initializer can set a sibling's initial origin before that
  sibling's origin script starts. For a timeline this sets only the first
  sample. An already running script retains control of its own property.
  Reads see earlier staged writes, the latest committed script values
  and the current timeline samples. A failed tick discards all staged
  results. See the [controller tests](Tests/SceneDrawingTests/SceneScriptControllerTests.swift).
- [Image layers](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IImageLayer.html)
  expose `getEffectCount()` and `getEffect(nameOrIndex)`. The zero-based
  order includes initially hidden effects. Scripts can read an
  [effect's](https://docs.wallpaperengine.io/en/scene/scenescript/reference/class/IEffect.html)
  name and visibility, and change visibility when it has no competing
  script. Visibility writes commit with the rest of the tick.
- On the current puppet layer, `getBoneIndex(name)`, `getBoneCount()`
  and `getBoneTransform(index)` expose the named skeleton and its world
  transforms. `translation()` reads the position. Passing a vector to
  `translation` produces a transform for `setBoneTransform`. Only the
  translation is applied, for the current tick, before skinning.
  `applyBonePhysicsImpulse` adds velocity to a bounded damped spring.
  It approximates the response without solving authored constraints or
  collisions. See the [puppet tests](Tests/SceneDrawingTests/ScenePuppetTests.swift).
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
  host mute or pause. Direct zero-argument transport commands targeting
  a missing soundtrack have no player to control. Missing property reads
  still fail. Previews do not grant audio output.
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
  anonymous `function () { ... }` or `() => { ... }` blocks. Locals are
  captured by value. Call the variable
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
  native extension skip the provider's free framing. Image puppets with
  bone controllers receive hits within the image rectangle. Per-bone
  collision geometry and model picking remain unsupported.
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
- Bitwise `&`, `^` and `|` use signed 32-bit operands. This supports
  boolean flags, inverted playback checks and integer percentage labels.
  Loose equality compares numbers with booleans numerically. Strict
  equality preserves the distinction. A script can use
  `value.hasOwnProperty("x")` to distinguish a vector from a scalar.
- Namespace imports resolve to three fixed Swift implementations. [WEMath](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEMath.html)
  provides angle conversion constants, mixing and smooth steps. [WEColor](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEColor.html)
  converts between RGB and HSV and scales RGB between normalized and byte
  ranges. [WEVector](https://docs.wallpaperengine.io/en/scene/scenescript/reference/module/WEVector.html)
  converts degrees to a 2D direction and back. The zero vector yields zero
  degrees. Imports cannot resolve paths, URLs or other module names.
- Bounded literal lists support selected `forEach` callbacks. A missing
  index in a list of labels returns `undefined`. When an update returns
  that result directly, the text keeps its previous value. The interpreter
  also handles assignment expressions, text indexing, `typeof` and a limited
  `instanceof String` check. See the [feature map](../docs/SCENE_FEATURE_COVERAGE.md)
  for remaining API gaps.

- Empty numeric lists support up to 64 values appended with `push`.
  Audio smoothers can update existing elements by bounded loop index,
  test `Array.isArray` and sum a list with a simple addition reducer.
  [Buffer tests](Tests/SceneDrawingTests/SceneScriptBufferTests.swift)
  cover rewinding, size limits and unsupported writes.
- After audio registration, a declaration may initialize up to 64 numbers
  or empty numeric rows in a single literal of at most 256 bytes. The
  scanner checks every element before treating the table as one data
  token. Audio scripts can read and replace individual numbers, prepend
  samples with `unshift` and remove the oldest sample with `pop`.
  Ordinary rows and direct indexing remain limited to 64 entries.
  A prepend followed by conditional eviction at a time-derived length
  can use a private rolling window with up to 2,048 samples per row,
  64 rows and 32,768 samples per binding. The interpreter recognizes
  side-effect-free loops for nonzero means and peaks excluding one index.
  Frame failures roll back the history along with other script state.
  [History tests](Tests/SceneDrawingTests/SceneScriptHistoryTests.swift)
  cover these limits and integer-prefix parsing with `parseInt`.
- Direct calls can refer to a named top-level helper declared
  anywhere in the same script. The [resize event guide](https://docs.wallpaperengine.io/en/scene/scenescript/reference/event/resizeScreen.html)
  shows this pattern. Helpers see their parameters, their own locals and the
  script globals. Arguments are passed by value. Helpers may declare literal defaults and a bounded rest parameter.
  A history loop can omit its exclusion index to visit every row.
  Required arguments must otherwise be present. The loader rejects synchronous cycles,
  missing targets and direct calls to exported handlers outside the timer
  restart described above. `console.log` evaluates its arguments without
  writing wallpaper or user data to the host log.
- Counted `for` loops accept one integer `let` or `var` counter, a comparison
  of that counter with a bound, and a unit step toward the bound. For example,
  `for (let i = 0; i < bands.length; i++)` can accumulate audio levels. The
  interpreter owns the counter. Reassigning it fails the frame. String
  padding loops using `while (text.length < bound)` or `<=` have the same
  iteration and frame limits. Bounded countdowns, equality checks between
  variables and guarded expiry queues use the same 128-iteration ceiling.
  Loops support `break`, `continue`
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
- Clock and playlist scripts can search text with `indexOf` or `lastIndexOf`,
  split labels, remove the first or last element with `shift` or `pop` and
  join strings. Arrays have at most 64 items and joined text has at most
  4,096 UTF-8 bytes.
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
  `slice()`, `substring()`, `trim()`, a first literal match with `replace()` and fixed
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
  Playback and timeline handlers can read position and duration. Metadata
  handlers can read duration and reset cached progress on track changes.
  These callbacks support `switch` on `MediaPlaybackEvent` constants,
  checks against script controls, `Date.now()`, arithmetic, `Math.min`,
  `Math.max` and calls to zero-argument helpers.
  A track without a known duration has no timeline. See the
  [interaction tests](Tests/SceneDrawingTests/SceneScriptInteractionTests.swift).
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
- `layer.getAnimation(name)` controls a named, non-scripted layer property
  timeline through `play()`, `pause()` and `stop()`. Puppet layers can
  receive `animationEvent(event, value)` at named clip markers. The event
  provides `name` and `frame`. Single, looping and mirrored clips with a
  constant positive rate deliver crossed markers in order, including frame
  zero. Each binding may handle up to 64 crossings per tick within the
  shared instruction budget. Timeline and sound commands commit only
  after the entire tick succeeds. See the
  [animation tests](Tests/SceneDrawingTests/SceneScriptAnimationEventTests.swift).

## Resource limits

Outside the dense controller path, each scene can run 64 script bindings and 128 KiB of source. A script can
contain 16 KiB, 2,048 tokens and 32 editor controls. Text values are limited
to 4,096 UTF-8 bytes. A scene can store 128 keys in total across `shared`
and `localStorage`, each at most 256 UTF-8 bytes long. Each timeline
can contain up to 4,096 keys across its channels. Parsing limits conditional
nesting to 12 levels, expression nesting to 24, and each expression to 64
nodes. Up to 32 helpers can each accept eight parameters. The longest call
chain is eight helpers. Active statements and expressions share a 64-level
stack. Each loop runs at most 128 iterations. Every binding, helper and loop
shares the same 8,192-step frame budget. The interpreter checks a 12 ms
deadline every 32 steps. If a running scene misses one wall-clock deadline
at the same output size, the renderer discards that tick's staged writes
and retains the last complete script state. The next tick has to succeed.
`SceneComposition.heldScriptFrameCount` records these holds separately from
skipped bindings and interrupted callbacks.
With saved-value playback enabled, a new scene that misses its first
wall-clock deadline can display the initial track values for one tick.
Initializers and pending property changes still run on the next tick.
Strict startup, property replacement, resize, rewind and instruction
limit errors still fail immediately.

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
