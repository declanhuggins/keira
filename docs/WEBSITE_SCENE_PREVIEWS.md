# Homepage Scene previews

## Paired recordings on keiraengine.com

The homepage features five Steam Workshop Scene projects. Each title links to the original Workshop project. The information dialog links the underlying illustration or photograph. The companion crop example also uses the Mt. Fuji recording.

| Workshop scene | Workshop creator | Artwork or photograph |
| --- | --- | --- |
| [Altitude](https://steamcommunity.com/sharedfiles/filedetails/?id=3381829256) | Opossum Caluromys Philander | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Mt. Fuji Japan](https://steamcommunity.com/sharedfiles/filedetails/?id=1926677846) | Lee Berserƙ 𒉭 | [Liger Pham](https://www.pexels.com/photo/mt-fuji-japan-1108701/) |
| [Sea](https://steamcommunity.com/sharedfiles/filedetails/?id=2665939987) | Max | [ぼず](https://www.pixiv.net/en/artworks/58828029) with [Flock of Birds by &lt; blank &gt;](https://steamcommunity.com/sharedfiles/filedetails/?id=2626112187) |
| [Hope](https://steamcommunity.com/sharedfiles/filedetails/?id=3423436775) | JL_Mavrick | [SamDoesArts](https://www.patreon.com/samdoesarts/) |
| [Abandoned Airport in Summer](https://steamcommunity.com/sharedfiles/filedetails/?id=1704469491) | Mélu-Chan 2027 | [Tokyo Genso, Haneda Airport](https://www.pixiv.net/en/artworks/5385435) |

On December 16, 2026 we rendered these five projects on macOS with [Keira’s built-in Swift renderer](SCENE_RENDERER_COMPONENT.md). Each project JSON and scene package matched the SHA-256 hashes from the December 12 Windows recording. The Windows side uses the upper left 1280 × 720 quadrant of that review’s original grid, recorded in Wallpaper Engine 2.8.0.42.

The Mac export used the MIT renderer’s Release build. A local driver called `SceneFrames.image(at:)` once for each of 360 frames, advancing the scene clock by 1/30 second per frame. It used a 1280 × 720 preview surface with SceneScript and system audio disabled. We compared samples with the signed Release executable and kept the full output of each frame, including the bright highlights in Altitude and stretched edges in Sea. The video shows the rendered scenes at a fixed cadence. It does not measure real-time playback performance.

### Matching the recordings

These are zero-based frame numbers. The Mac column starts from scene time zero. The Windows column starts from the first frame of the 240-frame review grid, which already includes a startup trim.

| Scene | First Mac frame | First Windows frame | Output frames at 30 fps |
| --- | ---: | ---: | ---: |
| Mt. Fuji Japan | 102 | 90 | 150 |
| Altitude | 107 | 87 | 150 |
| Sea | 43 | 32 | 189 |
| Hope | 86 | 70 | 168 |
| Abandoned Airport in Summer | 27 | 16 | 220 |

We estimated elapsed scene time at the start of each Windows clip using the archived fixed-step references and their startup trims. We checked feature motion and changes in brightness across the beginning, middle and end of each interval. In Hope, subtracting camera motion from the subject’s movement independently confirmed the offset to within a frame. For the other four scenes the estimates rely on the reference captures. Camera paths, particles and individual effects can still differ between renderers.

Preserve both sources at their original speed. Trim by frame index and set both input time bases with `settb=1/30,setpts=N` before stacking the frames. Put Keira on the left and Windows on the right in a single 2560 × 720 video track. Encode the same Keira interval separately for the expanded viewer. Use silent H.264 with BT.709, 4:2:0, the slow preset and fast start. The five-second Mt. Fuji loop uses two passes at 1,323 kbps with eight B-frames and SSIM tuning to preserve subtle motion within the 1 MiB opening media budget. Its expanded version uses CRF 19. The other scenes use CRF 22. Generate the WebP posters and thumbnails from each side’s first selected frame.

Check the frame count and presentation timestamps of both exports against the table. Decode the videos and compare each half with its source interval. The inline slider reveals the Windows half of the same track, so dragging, pausing and looping keep both halves on one clock. Change the media version in the URLs when replacing cached recordings or posters.

### Mac feature screenshots

The December 16 captures under `public/media/action/` are native Keira windows. The collection editor shows a temporary Daydreams collection with five thumbnails from Favorites. The Displays pane uses the Mac’s built-in screen with a sample Landscapes assignment and two temporary profiles. Both use isolated preferences. The Discover window shows Seyul’s Steam Workshop page in the running app, with Fujiyoshida selected. These three captures show only the app windows. CSS adds the desktop backgrounds. The other six images show the library, compact view and settings at two sizes.

On December 16, 2026, the maintainer approved the five credited comparisons and nine app screenshots for [keiraengine.com](https://keiraengine.com/). Keep the credits with the recordings and review replacement media before publishing it. The site does not distribute Workshop source packages. The [private comparison workflow](SCENE_AB_TESTING.md) remains separate from the website export.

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
