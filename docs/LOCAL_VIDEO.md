# Local movie wallpapers

In **Import Wallpapers**, select one or more MP4, M4V, MOV, WebM or MKV files.
Choose a content rating for the selected videos. Keira creates a project in
its ImportedWallpapers directory and generates a preview when it can decode
the first frame. The original movie stays in place. Reimporting an unchanged
file at the same path skips the duplicate. Importing a project folder or
`project.json` still adds that location to the library.

## WebM, MKV and WMV playback

Keira checks whether macOS can play the video track. If native decoding fails
for a local Matroska file or an existing WMV project, Keira looks for the Homebrew
[FFmpeg formula](https://formulae.brew.sh/formula/ffmpeg) under
`/opt/homebrew` or `/usr/local`. It never downloads a codec, runs a shell or
searches the current directory. If the tool is missing, a loose import reports
the problem. An existing project can still display its validated preview.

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
