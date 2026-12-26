# Favorite Scene corpus audit

> This historical review covers the external compatibility provider. For the current Swift renderer see [scene support](../SCENE_RENDERER_COMPONENT.md).

This audit converts visible failures in the local favorite-wallpaper corpus
into renderer contracts. The provider contains no Workshop-ID conditionals and
the repository does not bundle any favorite's artwork or package.

## Corpus and capture method

The July 16, 2026 favorite list contained 52 project IDs:

- 48 installed Scene projects were rendered;
- two Web projects and one Video project were outside this Scene-provider
  audit; and
- one favorite was not installed locally and had no `project.json` to inspect.

Each Scene was launched in its own provider process with an isolated status
token, native-surface session, muted audio, fixed 30 FPS, no input, and the same
installed shared assets used by Keira. The audit captured the provider's
IOSurface at +0.75, +2.5, and +5.0 seconds, for 144 timed captures. It then:

- scanned every provider log for loader errors, unsupported TEX formats,
  unresolved textures, shader compile failures, and Puppet parse failures;
- measured blank/low-information output and motion between the first and last
  capture; and
- visually compared the final capture with the creator preview in six contact
  sheets.

The audit never changed Keira's active-selection file. `WallpaperAgent` was PID
761 before and after the complete pass.

## Result

The final installed provider captured all 48 Scenes and all 144 frames:

| Check | Before corrections | Final provider |
| --- | ---: | ---: |
| Scene capture failures | 0 | 0 |
| Scenes with hard renderer diagnostics | 6 | 0 |
| Timed frames | 144 | 144 |
| Unintended blank Scene outputs | 1 | 0 |
| Puppet mesh parse failures in the observed cluster | 8 Scenes | 0 Scenes |

The automated low-information heuristic still identifies `2867182492`, whose
authored content is intentionally an almost-black error screen. Visual review
therefore classifies it as a false positive, not a blank renderer output.

The complete six-patch sequence was also applied from a fresh checkout of the
pinned upstream commit, rebuilt as an app, and passed all 20 provider policy
tests. This verifies the documented patch order rather than only the working
development tree.

The correction families are systemic:

- BC2/DXT3 upload support and packaged raster-to-TEX name resolution;
- shader-source compatibility for common HLSL aliases, casts, vector/scalar
  expressions, color-grading truncation, and safe effect-only passthrough;
- nested project-layer render-target ownership and final opaque presentation;
- world-projected lit overlays and bounded animated opacity, including the
  dog-eye blink failure in `3381829256`;
- child-particle spawn/death lifecycle and sequence/audio motion policies;
- authored UV extents on direct/deferred fast paths for padded legacy textures;
- structural MDLV/MDLA Puppet decoding instead of brittle version assumptions;
  and
- authoritative frame-rectangle inference for padded single-image animation
  atlases.

Representative quantitative recoveries include:

| Scene | Before | Final |
| --- | --- | --- |
| `2281052567` | 8 hard diagnostics; mean RGB 0.002 | 0 hard diagnostics; mean RGB 0.281 |
| `2411455579` | 2 shader failures; mean RGB 0.061 | 0 shader failures; mean RGB 0.321 |
| `3319121771` | transparent/blank; mean RGB 0.000 | full composition; mean RGB 0.470 |
| `3416122407` | unresolved packaged texture | texture resolved; 0 hard diagnostics |

A separate final stress capture sampled `3381829256` 40 times at 0.25-second
intervals through ten seconds. The dog's eye remained shaped and shaded across
the blink cycle; no white square appeared. The active selection and
`WallpaperAgent` also remained unchanged during that pass.

## Known limits

This is compatibility evidence, not an official-parity claim:

- older Puppet secondary channel-map/morph meshes are still skipped; MDLA0003
  auxiliary scalar streams are consumed so later clips parse, but their morph
  values are not yet rendered;
- `2784382079` remains substantially darker than its creator preview. Disabling
  lights does not change that output, so no unvalidated global exposure or
  lighting multiplier was introduced;
- `3162163215` begins with an authored intro opacity animation, so the fixed
  early capture is not a valid city-lighting comparison;
- the bright projector columns in `3463650326` are authored translucent image
  and effect layers, not a globally overpowered light-shaft shader, so the
  engine does not arbitrarily dim them; and
- ImageIO texture fallbacks and ignored unknown shader combos remain visible
  diagnostics even when a Scene renders successfully.

The audit should be repeated after changes to texture decoding, shader
translation, layer composition, Puppet parsing, animation layout, or final
presentation. Production acceptance still requires a redistributable golden
corpus, provenance and sandbox review, performance coverage, and multi-display
validation.
