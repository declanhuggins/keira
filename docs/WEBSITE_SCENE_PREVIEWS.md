# Wallpaper credits and comparison method

The [comparison gallery](https://keiraengine.com/#browse) pairs a recording
from Keira with the same project running in Wallpaper Engine on Windows.
The clips illustrate visual differences. For a performance comparison,
measure the running applications directly.

| Wallpaper | Workshop creator | Artwork or photograph |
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

## Comparing recordings

### Exporting diagnostic Mac frames

Use this tool to inspect fixed inputs. For interactive wallpapers, compare
recordings with [matched pointer motion](SCENE_AB_TESTING.md).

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

Compare the same project version and settings on each system. Use capture
timestamps to match the frames. Check fixed landmarks across the divider
and watch the full loop for drift.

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
