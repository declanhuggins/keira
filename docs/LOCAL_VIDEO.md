# Local movie wallpapers

In **Import Wallpapers**, select one or more MP4, M4V, MOV, WebM, MKV or WMV files.
Choose a content rating for the selected videos. Keira creates a project in
its ImportedWallpapers directory and generates a preview when it can decode
the first frame. The original movie stays in place. Reimporting an unchanged
file at the same path skips the duplicate. Importing a project folder or
`project.json` still adds that location to the library.

## WebM, MKV and WMV playback

Keira uses macOS playback first. If a WebM, MKV or WMV file won’t play,
Keira can use FFmpeg to make a compatible copy. You can also import an
H.264 MP4 instead.

In **Settings → Library Locations → Choose FFmpeg…**, select a trusted
standalone Mac executable named `ffmpeg` with libx264 and AAC support.
Keira verifies the file against the copy you approved. If you replace or
update it, choose it again. Keira also recognizes an existing Homebrew
installation automatically. It never downloads a converter or searches a
wallpaper folder for one.

The optional conversion keeps the first video and first available audio
stream. It produces H.264 video up to 60 fps and stereo AAC in an MP4.
This conversion is lossy. Subtitles, chapters, additional audio streams,
alpha and HDR fidelity are outside its scope. Native playback keeps the
original tracks. For existing WebM, MKV or WMV project files, the desktop and
preview windows can use the cached MP4. Other system surfaces still read the
original project. Importing the movie file itself saves the playable copy
inside a separate project that the other surfaces can read.

## Limits and storage

- Local movies must be regular files up to 8 GiB. Matroska input must start
  with the EBML header and WMV must start with the ASF header GUID.
  Symbolic links and remote URLs are rejected.
- Keira opens the selected file and passes the handle to the helper. The
  helper only receives the [pipe input protocol](https://ffmpeg.org/ffmpeg-protocols.html#pipe)
  and the fixed Matroska or ASF demuxer for that container. Its sandbox blocks network access and
  restricts writes to a fresh temporary folder.
- Conversion requires 2.25 GiB of free space. It accepts up to 16,777,216
  pixels per frame, 30 minutes of media, and under 2 GiB of output. It
  times out after ten minutes. A converted file must pass AVFoundation
  playback checks before it can enter the library.
- Conversions run one at a time. Before converting, Keira retains up to
  4 GiB of recent MP4 files under
  `~/Library/Caches/Keira/VideoConversions`. File identity, size and
  modification time distinguish different source revisions. Repeated
  playback reuses a matching playable file.
