# Homepage Scene previews

## Recording a new build

Maintainers can find the shot list and export sizes in `DEMO_CAPTURE.md`
in the website checkout. Record the running Release app on a clean
test desktop for walkthroughs. Capture the selection, the action and its result
in one take. Keep the original video, a clean still and the precise build
revision together outside Git. For comparisons, match the source projects and
verify timing again before encoding. The offsets below apply to the December 25 recordings.

## Paired recordings on keiraengine.com

The homepage features 12 Steam Workshop Scene projects. Each title links to the original Workshop project. The information dialog links the original artwork or photograph where the creator provides a credit. The companion crop example also uses the Mt. Fuji recording.

| Workshop scene | Workshop creator | Artwork or photograph |
| --- | --- | --- |
| [Altitude](https://steamcommunity.com/sharedfiles/filedetails/?id=3381829256) | Opossum Caluromys Philander | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Mt. Fuji Japan](https://steamcommunity.com/sharedfiles/filedetails/?id=1926677846) | Lee Berserƙ 𒉭 | [Liger Pham](https://www.pexels.com/photo/mt-fuji-japan-1108701/) |
| [Sea](https://steamcommunity.com/sharedfiles/filedetails/?id=2665939987) | Max | [ぼず](https://www.pixiv.net/en/artworks/58828029) with [Flock of Birds by &lt; blank &gt;](https://steamcommunity.com/sharedfiles/filedetails/?id=2626112187) |
| [Hope](https://steamcommunity.com/sharedfiles/filedetails/?id=3423436775) | JL_Mavrick | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Abandoned Airport in Summer](https://steamcommunity.com/sharedfiles/filedetails/?id=1704469491) | Mélu-Chan 2027 | [Tokyo Genso, Haneda Airport](https://www.pixiv.net/en/artworks/5385435) |
| [Summer Feeling](https://steamcommunity.com/sharedfiles/filedetails/?id=2477602742) | Atham | [Chigu](https://www.pixiv.net/en/artworks/69618131) |
| [Mono No Aware](https://steamcommunity.com/sharedfiles/filedetails/?id=3416122407) | Opossum Caluromys Philander | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Summer sea](https://steamcommunity.com/sharedfiles/filedetails/?id=2410519339) | Max | [K Hati](https://www.pixiv.net/en/artworks/62916918) |
| [Snowfall](https://steamcommunity.com/sharedfiles/filedetails/?id=3324805657) | Opossum Caluromys Philander | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Dream View](https://steamcommunity.com/sharedfiles/filedetails/?id=3379798119) | YSL northway | See the Workshop page |
| [Provence](https://steamcommunity.com/sharedfiles/filedetails/?id=3771397959) | Opossum Caluromys Philander | [Sukudraws](https://linktr.ee/sukudraws) |
| [Sérénité](https://steamcommunity.com/sharedfiles/filedetails/?id=3644174262) | Opossum Caluromys Philander | [SamDoesArts](https://www.patreon.com/samdoesarts/) |

The December 25, 2026 gallery opens with Hope. The Mac and Windows copies
of each `project.json` and `scene.pkg` matched by SHA-256. The Windows capture
records the Wallpaper Engine window, timestamps and pointer coordinates. The
private capture driver warms up [Keira’s Swift renderer](SCENE_RENDERER_COMPONENT.md)
before replaying those inputs with the original scene properties and camera
motion. Each half is 1280 × 720 at 30 fps. The silent clips show rendering
differences. They do not measure real-time performance.

The default recording holds the pointer still. Seven scenes also have a
**Cursor effects** recording with the same motion on both platforms.
The toggle remains available during comparison and in the expanded viewer.

### Exporting diagnostic Mac frames

The following tool is useful for inspecting a static input. Production takes
use the separate timestamp and pointer replay described above.

Use a private copy of each packed project and the matching shared assets.
The [sequence exporter](../script/export_scene_sequence.py) links a separate
[fixed-step driver](../script/scene_sequence.swift) against the MIT Release
build. The driver calls the same `SceneFrames` code as the app, with project
defaults, SceneScript off, and no audio, pointer or desktop session. It advances
by 1/30 second through every frame, including frames before the first requested
sample. This keeps the history of stateful effects intact when comparing edits.

On a Mac with Xcode, Metal, FFmpeg and ffprobe, set `copy` to a directory
containing `assets/` and the numbered project copies. Rebuild after changing
renderer sources. If using a custom `--build-root`, pass it to both commands.

```sh
KEIRA_RENDERER=mit ./script/build_scene_renderer.sh build --configuration Release
review="$(mktemp -d)"
./script/export_scene_sequence.py --project "$copy/1926677846" --assets "$copy/assets" \
  --frames 60 135 209 --output "$review/fuji"
python3 -m unittest script/Tests/test_export_scene_sequence.py
```

The sample command saves three 1280 × 720 PNGs named by the original Mac frame
index. Omit `--frames` for the complete 360-frame lossless FFV1 movie
`keira.mkv`. Each run requires a new output directory. Only successful runs
produce `manifest.json`. Check its project and package hashes against the Windows
recording before assessing a visual change. Review the frames before and after
H.264 encoding. The tool leaves the website and current desktop untouched.

### Matching the recordings

Use the [website capture table](https://github.com/declanhuggins/keiraengine-com/blob/main/DEMO_CAPTURE.md#workshop-comparisons)
for the lead-in of each current take. After resampling the timestamped
Windows frames to 30 fps, add the lead-in to the zero-based Windows frame
index to get the Mac frame index. For Hope, pair Windows frames 60–209 with
Mac frames 77–226. With cursor effects on, pair Windows frames 270–449 with
Mac frames 287–466. Recheck offsets on each new capture. Inspect the motion
of fixed landmarks across the divider over the entire loop.

Preserve both sources at their original speed. Put Keira on the left and
Windows on the right of one 2560 × 720 silent H.264 track with BT.709 color,
4:2:0 sampling and fast start. Both the inline and expanded viewer use this
track, so pausing or dragging the divider keeps both halves on one clock.
Check the decoded halves against their sources. Generate the posters and
thumbnail from the first paired frame and version all replacement assets.

### Measuring visual agreement

The [frame scorer](../script/score_scene_frames.py) uses NumPy and Pillow
in a separate analysis environment. Give it two directories of 1280 × 720
RGB PNG files named `frame-NNNN.png`. The offset is the Mac index minus
the Windows index. For example, a Fuji comparison with Mac frames 60,
135 and 209 needs Windows frames 40, 115 and 189.

```sh
python3 script/score_scene_frames.py --reference "$review/windows-fuji" \
  --candidate "$review/fuji" --offset 20
```

The command rejects missing or extra numbered frames. Add `--json` for
per-frame measurements. The bar counts pixels where **all three** decoded
channels differ by at most 10 out of 255. RGB mean absolute error measures
the size of differences. Luma SSIM measures local structure in non-overlapping
8 × 8 windows using Rec. 709 coefficients. Exact matches require equal decoded
RGB values across the entire frame.

For a quick check, take nine samples per interval including both
endpoints. Add `round(i * (length - 1) / 8)` to each first frame for
`i = 0…8`, rounding ties to even. Keep the full frame and the fixed offsets. Check package hashes before comparing. Video compression,
cursor history, random particle placement and clock differences can all
reduce agreement. Check movement, unsupported projects and live frame rates
separately. Do not interpret the bar as a percentage of engine features.

### Mac screenshots and walkthroughs

The [Mac guide](https://keiraengine.com/guide/) contains 11 silent,
on-demand recordings. The December 25 session used an instrumented copy
of the native app with isolated preferences and pairing disabled. The Library
included 255 macOS wallpapers, Keira’s bundled example and a curated set
of projects and videos. Other windows were hidden during capture.

The desktop walkthroughs play local video exports of the featured scenes.
The menu recording uses Keira’s menu controls in a native popover.
The other walkthroughs cover Apple Aerials, Discover, compact browsing,
collections, display profiles, the editor, playback rules, motion on hover
and rendering quality. The [feature gallery](https://keiraengine.com/#features)
includes 17 zoomable screenshots. The additional views show automation,
scheduling, app rules, global shortcuts, translation and system integration.
Hope provides the background for the window captures.

Keep the credits with each recording and review replacement media before
publishing it. The site does not distribute Workshop project packages. Keep
the [private comparison workflow](SCENE_AB_TESTING.md) separate from the
website export.

## Earlier Wallpaper Engine examples

The earlier gallery used the original unpacked project archives that Biohazard links in the Workshop descriptions. The photographs in those archives match the source downloads pixel for pixel. The photographers released their work under [CC0](https://creativecommons.org/publicdomain/zero/1.0/).

| Workshop scene | Scene creator | Original photograph |
| --- | --- | --- |
| [Tropical Downpour (21:9)](https://steamcommunity.com/sharedfiles/filedetails/?id=932722750) | Biohazard | Ken Kistler, [Tropical Rain Forest Jungle](https://www.publicdomainpictures.net/en/view-image.php?image=93402&picture=tropical-rain-forest-jungle) |
| [Campfire (1080p)](https://steamcommunity.com/sharedfiles/filedetails/?id=932720254) | Biohazard | Bryan Leaman, [Camp Fire](https://www.publicdomainpictures.net/en/view-image.php?image=204563&picture=camp-fire) |

Biohazard [allows reuse of assets from his example wallpapers](https://steamcommunity.com/app/431960/discussions/0/350542683204507949/). In a discussion about personal websites, the Wallpaper Engine team [confirmed that its assets and effects can be used in wallpaper exports](https://steamcommunity.com/app/431960/discussions/2/1661194916741314074/) subject to the underlying asset rights. The earlier gallery used silent rendered excerpts to demonstrate compatibility and credits both the Scene creator and the photographers.

Keira's isolated macOS Scene provider rendered the samples. Each 4.6-second silent H.264 excerpt contains 138 unique frames at 1280 × 720 and 30 fps. The staged renderer executable has SHA-256 `7d9e4dae1dba89d984b230e8282533bc40f0fbafc790874ac87801c17ba75181`. Visual review used the creator's Workshop stills. A Windows Wallpaper Engine capture was unavailable for frame comparison.

The evaluation also rendered Biohazard's [Jungle River (1080p)](https://steamcommunity.com/sharedfiles/filedetails/?id=932722060), based on George Hodan's CC0 photograph [Jungle](https://www.publicdomainpictures.net/en/view-image.php?image=23251&picture=jungle). Keira's grading differed visibly from the Workshop still around the god-ray effect, so the clip was held from the gallery.

## Earlier Keira-authored demos

Quinault River and Purple Haze were direct captures from the bundled Keira Scene provider on macOS. Each original photograph was cropped for a 16:9 Scene and loaded as a texture. Keira translated the authored GLSL material into a Metal pipeline and rendered each frame.

| Preview | Photograph | Scene animation |
| --- | --- | --- |
| Quinault River | Danielle Archuleta / National Park Service. The agency lists the image as public domain. [National Park Service original](https://www.nps.gov/npgallery/AssetDetail/f249cb8e-155d-4519-3e9c-8e5ade26713f) | A shoreline mask confines crossing waves and animated highlights to the river. A gradual change in sampling position gives the scene a slow drift. |
| Purple Haze | NASA / ISS Expedition 75, image ISS075-E-88592. [NASA Earth Observatory original](https://science.nasa.gov/earth/earth-observatory/purple-haze-aurora/) · [NASA image-use guidance](https://www.nasa.gov/nasa-brand-center/images-and-media/) | A color-selective mask makes the green and violet bands shimmer and shift while a slow viewport drift changes the framing. |

Each unpacked Scene used one 2D image quad with a time-driven fragment shader. The capture used the [isolated Scene diagnostic path](SCENE_RENDER_DIAGNOSTICS.md) with a 1280 × 720 rendition on an Apple M3. The provider compiled both shaders and published a dedicated IOSurface. The sampler copied its BGRA frames directly, and the system WallpaperAgent process set stayed unchanged. Post-processing encoded the sampled frames as silent H.264 and resized the first frame for the WebP thumbnail. Each 4.6-second clip contains 138 frames sampled at 30 FPS. These are authored previews based on still photographs, so their animation illustrates the effects and differs from the motion of the original phenomena.

The bundled renderer executable used for these captures has SHA-256 `7d9e4dae1dba89d984b230e8282533bc40f0fbafc790874ac87801c17ba75181`.
