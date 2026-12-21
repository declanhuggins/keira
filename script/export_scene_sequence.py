#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce the website's fixed-time Keira Scene captures from private copies."""

from __future__ import annotations

import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parents[1]
DEFAULT_BUILD = ROOT / ".build/keira-renderer"
FRAME_COUNT = 360


def parse_args(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, required=True, help="Copied project.json or its directory")
    parser.add_argument("--assets", type=Path, required=True, help="Copied shared assets directory")
    parser.add_argument("--output", type=Path, required=True, help="New private output directory")
    parser.add_argument("--build-root", type=Path, default=DEFAULT_BUILD, help="Trusted MIT Release build root")
    parser.add_argument("--frames", type=int, nargs="+", help="Zero-based PNG indices, default all 360 frames as FFV1")
    args = parser.parse_args(argv)
    if args.frames:
        if not all(0 <= frame < FRAME_COUNT for frame in args.frames):
            parser.error("frame indices must be in 0...359")
        args.frames = sorted(set(args.frames))
    return args


def local_path(path: Path) -> Path:
    """Accept system temporary directories, rejecting links in scene and output paths."""
    path = path.expanduser().absolute()
    if sys.platform == "darwin" and path.parts[1:2] in (("var",), ("tmp",)):
        path = Path("/private", *path.parts[1:])
    if ".." in path.parts or path.resolve() != path:
        raise ValueError(f"expected a local path without links or traversal: {path}")
    return path


@contextmanager
def regular_input(path: Path, limit: int):
    flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW_ANY", os.O_NOFOLLOW)
    with os.fdopen(os.open(path, flags), "rb") as handle:
        info = os.fstat(handle.fileno())
        if not stat.S_ISREG(info.st_mode) or not 0 < info.st_size <= limit:
            raise ValueError(f"invalid file or size: {path}")
        yield handle, info.st_size


def digest(path: Path, limit: int) -> str:
    with regular_input(path, limit) as (handle, remaining):
        result = hashlib.sha256()
        while remaining:
            data = handle.read(min(remaining, 1024 * 1024))
            if not data:
                raise ValueError(f"short read: {path}")
            result.update(data)
            remaining -= len(data)
        return result.hexdigest()


def build_driver(build: Path, driver: Path) -> None:
    """Link the same SwiftPM objects and provider sources used in a Release capture."""
    build = build.expanduser().resolve()
    product = build / "swift/out/Products/Release"
    module = build / "swift/out/Intermediates.noindex/GeneratedModuleMaps/SceneFontRaster.modulemap"
    helper = build / "Release/output/KeiraSceneRenderer.app/Contents/Resources"
    provider = ROOT / "KeiraRenderer/Sources/KeiraSceneProvider"
    metadata = helper / "KeiraSceneRenderer.json"
    if not module.is_file() or not metadata.is_file() or json.loads(metadata.read_bytes()).get("implementation") != "KeiraRenderer":
        raise ValueError(f"build the MIT renderer in Release mode under {build} first")
    objects = [product / f"{name}.o" for name in ("KeiraFilters", "SceneInput", "SceneDrawing", "SceneFontRaster")]
    if (helper / "Licenses/FreeType-LICENSE.txt").is_file():
        font_root = subprocess.check_output([ROOT / "script/prepare_scene_fonts.sh"], text=True).strip()
        objects.append(Path(font_root) / "libfreetype.a")
    sources = [provider / f"{name}.swift" for name in ("Launch", "NativeSession", "SceneFrames")]
    subprocess.run([
        "xcrun", "swiftc", "-swift-version", "6", "-O", "-parse-as-library", "-I", product,
        "-Xcc", f"-fmodule-map-file={module}", ROOT / "script/scene_sequence.swift",
        *sources, *objects, "-o", driver,
    ], check=True)


def capture(driver: Path, project: Path, assets: Path, output: Path, frames: list[int] | None) -> None:
    indices = frames if frames is not None else list(range(FRAME_COUNT))
    command = [driver, project, assets, ",".join(map(str, indices))]
    movie = output / "keira.mkv"
    encoder = ["ffmpeg", "-nostdin", "-v", "error", "-n", "-f", "rawvideo",
               "-pixel_format", "bgra", "-video_size", "1280x720", "-framerate", "30",
               "-i", "pipe:0", "-an", "-threads", "2"]
    if frames is None:
        encoder += ["-c:v", "ffv1", "-level", "3", "-pix_fmt", "bgr0", movie]
    else:
        encoder += ["-pix_fmt", "rgb24", "-start_number", "0", output / "sample-%04d.png"]
    with (output / "renderer.log").open("xb") as log, subprocess.Popen(
        command, stdout=subprocess.PIPE, stderr=log
    ) as renderer:
        try:
            result = subprocess.run(encoder, stdin=renderer.stdout)
        finally:
            renderer.stdout.close()
        if renderer.wait():
            raise RuntimeError(f"renderer failed, see {log.name}")
        result.check_returncode()

    if frames is None:
        count = subprocess.check_output([
            "ffprobe", "-v", "error", "-select_streams", "v:0", "-count_packets",
            "-show_entries", "stream=nb_read_packets", "-of", "csv=p=0", movie,
        ], text=True)
        if int(count) != FRAME_COUNT:
            raise RuntimeError("incomplete frame sequence")
    else:
        if len(list(output.glob("sample-*.png"))) != len(frames):
            raise RuntimeError("incomplete frame samples")
        for position, index in enumerate(frames):
            (output / f"sample-{position:04d}.png").rename(output / f"frame-{index:04d}.png")


def export(args) -> None:
    project, assets, output = map(local_path, (args.project, args.assets, args.output))
    if project.is_dir():
        project = local_path(project / "project.json")
    if project.name != "project.json" or not assets.is_dir():
        raise ValueError("expected project.json and a directory of shared assets")
    if any(base in output.parents for base in (project.parent, assets, ROOT / "public")):
        raise ValueError("use a private output directory outside the source and website")
    with regular_input(project, 16 << 20) as (handle, size):
        project_bytes = handle.read(size)
    manifest = json.loads(project_bytes)
    if (not isinstance(manifest, dict) or str(manifest.get("type")).lower() != "scene" or
            manifest.get("file", "scene.json") not in ("scene.json", "scene.pkg")):
        raise ValueError("the website exporter requires a packed scene.pkg project")
    sources = {"projectSHA256": hashlib.sha256(project_bytes).hexdigest(),
               "packageSHA256": digest(local_path(project.with_name("scene.pkg")), 4 << 30)}
    output.mkdir(mode=0o700, parents=True, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="keira-sequence-") as temp:
        driver = local_path(Path(temp) / "renderer")
        build_driver(args.build_root, driver)
        meta = dict(sources=sources, driverSHA256=digest(driver, 256 << 20),
                    width=1280, height=720, fps=30, sceneScript=False, audio=False,
                    frames=args.frames if args.frames is not None else list(range(FRAME_COUNT)))
        capture(driver, project, assets, output, args.frames)
    (output / "manifest.json").write_text(json.dumps(meta, indent=2) + "\n")


if __name__ == "__main__":
    try:
        export(parse_args())
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(f"Scene sequence export failed: {error}")
