# Application rules

Keira now has a renderer-independent application-rules model, pure
evaluator, and versioned JSON persistence. Rules are keyed by the macOS bundle
identifier and support only public-API states: `isRunning`, `isFocused`, and
`isFullscreen`. Every rule retains an independent playback action—`keepRunning`,
`mute`, `pause`, or `stopAndRelease`—and may additionally load a wallpaper,
playlist, or named display profile when it becomes the deterministic winner.
The separate automatic-playback policy can also react to
visible applications and public Core Audio per-process output state.

Conflict resolution is deterministic and does not depend on list order:

1. Higher explicit priority.
2. More specific condition (`isFullscreen`, `isFocused`, then `isRunning`).
3. More resource-conservative action (`stopAndRelease`, `pause`, `mute`, then
   `keepRunning`).
4. Canonical bundle identifier, then stable rule UUID.

Rules persist atomically at
`~/Library/Application Support/Keira/application-rules.json`. The loader reads
the schema header before the body. An unsupported schema produces a typed
error, and saving refuses to overwrite that file, so a newer configuration is
never silently replaced. During an upgrade, Keira atomically moves the former
data root here. If a collision prevents that move, the former rules file
remains a read-only fallback and is never overwritten.

The playback monitor constructs snapshots from
`NSWorkspace.shared.runningApplications` and `frontmostApplication`, then adds
fullscreen state using public `CGWindowList` geometry. Launch, termination, and
focus notifications refresh immediately; a low-frequency poll catches
fullscreen transitions. One WindowServer snapshot serves both generic
fullscreen policy and application rules.

Settings → **Application Rules** provides an application-bundle picker, manual bundle-ID
entry, enabled state, condition, playback action, optional content action,
bounded priority, and removal. Edits
update the active policy in place and persist after a short debounce; they do
not rebuild or flash the renderer.

System sleep and an inactive macOS user session release all desktop renderers.
Display sleep also releases renderers when its preference is set to Stop and
free memory. A manual pause remains latched through these transitions.
Configured battery and Low Power Mode actions remain authoritative when a rule matches. Otherwise a matching
rule overrides generic visible/fullscreen/audio application behavior, so
`keepRunning` is an explicit per-app exception. Display-sleep behavior is a
separate user preference. When multiple automatic conditions apply at once,
Keira selects the most restrictive requested action: `stopAndRelease`, then
`pause`, then `mute`, then `keepRunning`. A mute-only condition therefore never
resumes a wallpaper that another active condition requires paused.

This feature changes only host policy. Scene providers can opt into dynamic
policy mute through the authenticated `live-muted-v1` control capability.
