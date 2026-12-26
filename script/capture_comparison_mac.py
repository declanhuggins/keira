#!/usr/bin/env python3
"""Record lossless Scene comparison clips from isolated Keira providers."""

from __future__ import annotations

import argparse
import fcntl
from fractions import Fraction
import json
import os
from pathlib import Path, PureWindowsPath
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

from audit_scene_corpus import resolve_project_directory
from export_scene_render import (
    DEFAULT_ASSETS,
    DEFAULT_RUNTIME,
    DEFAULT_WORKSHOP,
    REPOSITORY_ROOT,
    SESSION_ROOT,
    provider_environment,
    resolve_project,
    resolve_runtime,
    sha256,
    stop_owned_child,
    wait_for_json,
    wallpaper_agent_pids,
)


WIDTH = 1280
HEIGHT = 720
STAGED_RUNTIME = REPOSITORY_ROOT / "dist" / "Keira-staged.app"
SAMPLER_SOURCE = Path(__file__).with_name("scene_renderer") / "paired_iosurface_capture.m"


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ids", nargs="+", help="Steam Workshop Scene IDs")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--runtime", type=Path)
    parser.add_argument("--assets", type=Path, default=DEFAULT_ASSETS)
    parser.add_argument("--workshop-root", type=Path, default=DEFAULT_WORKSHOP)
    parser.add_argument("--fps", type=int, default=30)
    parser.add_argument("--seconds", type=int, default=10)
    parser.add_argument("--scene-script", action="store_true",
                        help="Run the selected scenes' authored SceneScript in the isolated provider")
    parser.add_argument("--resume", action="store_true", help="Skip matching, verified clips")
    args = parser.parse_args()
    if not all(project_id.isascii() and project_id.isdecimal() and 0 < len(project_id) <= 20
               for project_id in args.ids):
        parser.error("IDs must be decimal Steam Workshop IDs")
    if not 1 <= args.seconds <= 30 or not 1 <= args.fps <= 60:
        parser.error("seconds must be 1–30 and FPS 1–60")
    return args


def source_project(workshop: Path, project_id: str) -> tuple[Path, Path]:
    directory_id, entry = resolve_project_directory(workshop, project_id)
    if entry is None:
        raise FileNotFoundError(f"Workshop project not installed: {project_id}")
    _, project = resolve_project(argparse.Namespace(
        id=directory_id, workshop_root=workshop,
    ))
    if project.is_symlink() or project.resolve() != project:
        raise ValueError("expected a regular installed project path")
    manifest_id = str(entry.get("workshopid") or project_id)
    if manifest_id != project_id:
        raise ValueError(f"installed manifest identifies project {manifest_id}, expected {project_id}")

    authored_name = str(entry.get("file") or "scene.pkg")
    if PureWindowsPath(authored_name).drive:
        raise ValueError("package must be inside its Workshop project")
    authored_file = project.parent / authored_name.replace("\\", "/")
    if not authored_file.resolve().is_relative_to(project.parent):
        raise ValueError("package must be inside its Workshop project")
    package = authored_file.with_suffix(".pkg")
    if not package.is_file():
        package = project.parent / "scene.pkg"
    if not package.is_file() or package.is_symlink() or package.resolve() != package:
        raise FileNotFoundError("comparison capture requires a regular installed Scene package")
    if not package.is_relative_to(project.parent):
        raise ValueError("package must be inside its Workshop project")
    return project, package


def matches_capture(directory: Path, expected: dict) -> bool:
    try:
        path = directory / "manifest.json"
        clip = directory / "keira.mkv"
        manifest = json.loads(path.read_text(encoding="utf-8"))
        return (
            isinstance(manifest, dict)
            and manifest.get("status") == "captured"
            and all(manifest.get(key) == value for key, value in expected.items())
            and clip.stat().st_size == manifest.get("clipBytes")
            and sha256(clip) == manifest.get("clipSHA256")
        )
    except (OSError, ValueError):
        return False


def pin_runtime(runtime: Path, directory: Path) -> tuple[Path, str]:
    """Keep the bundled executable and its resources on one version per batch."""
    digest = sha256(runtime)
    bundle = next((parent for parent in runtime.parents if parent.suffix == ".app"), None)
    if bundle is None:
        return runtime, digest
    before = bundle.stat()
    pinned_bundle = directory / bundle.name
    subprocess.run(
        ["/usr/bin/ditto", str(bundle), str(pinned_bundle)], check=True, timeout=60,
    )
    after = bundle.stat()
    pinned = pinned_bundle / runtime.relative_to(bundle)
    if (
        (before.st_ino, before.st_mtime_ns, before.st_ctime_ns)
        != (after.st_ino, after.st_mtime_ns, after.st_ctime_ns)
        or sha256(runtime) != digest
        or sha256(pinned) != digest
    ):
        raise RuntimeError("renderer bundle changed while being pinned")
    return pinned, digest


def wait_for_ready(
    path: Path, process: subprocess.Popen, token: str, timeout: float,
) -> None:
    deadline = time.monotonic() + timeout
    while (remaining := deadline - time.monotonic()) > 0:
        reply = wait_for_json(path, process, remaining)
        if reply.get("token") != token or reply.get("pid") != process.pid:
            raise RuntimeError("readiness status did not match the owned provider")
        if reply.get("status") == "ready":
            return
        if reply.get("status") != "starting":
            raise RuntimeError(f"provider failed to start: {reply.get('message', reply.get('status'))}")
        time.sleep(min(0.05, remaining))
    raise TimeoutError("provider did not finish starting")


def wait_for_surface(
    path: Path, process: subprocess.Popen, token: str, timeout: float,
) -> int:
    deadline = time.monotonic() + timeout
    while (remaining := deadline - time.monotonic()) > 0:
        reply = wait_for_json(path, process, remaining)
        if reply.get("sessionToken") != token or reply.get("providerPID") != process.pid:
            raise RuntimeError("IOSurface descriptor did not match the owned provider")
        if (surface_id := int(reply.get("surfaceID", 0))) > 0:
            return surface_id
        time.sleep(min(0.05, remaining))
    raise TimeoutError("provider did not publish an IOSurface")


def record_surface(
    args: argparse.Namespace, project: Path, runtime: Path, sampler: Path, scratch: Path,
) -> dict:
    session_directory = SESSION_ROOT / f"comparison-{uuid.uuid4().hex}"
    session_directory.mkdir(parents=True, mode=0o700)
    session = session_directory / "scene-session.json"
    status = scratch / "provider-status.json"
    status_token, session_token = uuid.uuid4().hex, uuid.uuid4().hex + uuid.uuid4().hex

    provider_args = argparse.Namespace(
        assets=args.assets, object_filter=None, diagnostic_frame=None, frame_stages=False,
        frame_after_object=None, parallax=None, audio_level=None, property=[],
    )
    environment = provider_environment(
        provider_args, project, status, status_token, session, session_token, scratch,
    )
    environment.update({
        "SCENE_JS_RUNTIME": "1" if args.scene_script else "0",
        "SCENE_GUI_MAX_FPS": str(args.fps),
        "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": str(WIDTH),
        "KEIRA_SCENE_RENDITION_PIXEL_HEIGHT": str(HEIGHT),
    })

    process = None
    before_pids = wallpaper_agent_pids()
    try:
        with (scratch / "provider.log").open("wb") as log:
            started = time.monotonic()
            process = subprocess.Popen(
                [str(runtime)], cwd=project.parent, env=environment, stdin=subprocess.PIPE,
                stdout=log, stderr=subprocess.STDOUT,
            )
            wait_for_ready(status, process, status_token, 90)
            ready_seconds = time.monotonic() - started
            surface_id = wait_for_surface(session, process, session_token, 90)
            published_seconds = time.monotonic() - started
            timing = scratch / "cadence.json"
            with (scratch / "frames.bgra").open("wb") as raw:
                invoked = time.monotonic()
                subprocess.run(
                    [str(sampler), str(surface_id), str(args.seconds * args.fps),
                     str(args.fps), str(timing)],
                    stdout=raw, check=True, timeout=args.seconds + 20,
                )
            if process.poll() is not None:
                raise RuntimeError(f"provider exited during capture (status {process.returncode})")
            cadence = json.loads(timing.read_text(encoding="utf-8"))
            cadence["providerReadyElapsedSeconds"] = ready_seconds
            cadence["iosurfacePublishedElapsedSeconds"] = published_seconds
            cadence["samplerInvokedAfterSurfaceSeconds"] = invoked - started - published_seconds
    finally:
        try:
            if process is not None:
                stop_owned_child(process)
        finally:
            session.unlink(missing_ok=True)
            session_directory.rmdir()
        if wallpaper_agent_pids() != before_pids:
            raise RuntimeError("live WallpaperAgent process changed during isolated capture")
    return cadence


def capture(
    args: argparse.Namespace, project_id: str, runtime: Path, runtime_hash: str,
    sampler: Path, ffmpeg: str, ffprobe: str,
) -> str:
    project, package = source_project(args.workshop_root, project_id)
    directory = args.output / project_id
    directory.mkdir(mode=0o700, exist_ok=True)
    if directory.is_symlink():
        raise ValueError("refusing to write through a linked capture directory")
    expected = {
        "schemaVersion": 1,
        "projectID": project_id,
        "projectDirectoryID": project.parent.name,
        "projectSHA256": sha256(project),
        "packageSHA256": sha256(package),
        "runtimeSHA256": runtime_hash,
        "sceneScriptEnabled": args.scene_script,
        "width": WIDTH,
        "height": HEIGHT,
        "fps": args.fps,
        "frameCount": args.seconds * args.fps,
        "durationSeconds": args.seconds,
    }
    if args.resume and matches_capture(directory, expected):
        return "verified existing capture"
    if sha256(runtime) != runtime_hash:
        raise RuntimeError("the renderer changed while the batch was running")

    with tempfile.TemporaryDirectory(prefix=".capture-", dir=directory) as temporary:
        scratch = Path(temporary)
        try:
            cadence = record_surface(args, project, runtime, sampler, scratch)
            raw = scratch / "frames.bgra"
            if (cadence["sampledFrames"] != expected["frameCount"]
                    or raw.stat().st_size != expected["frameCount"] * WIDTH * HEIGHT * 4):
                raise RuntimeError("IOSurface sampler did not produce the requested frame count")
            clip = scratch / "keira.mkv"
            subprocess.run([
                ffmpeg, "-nostdin", "-hide_banner", "-loglevel", "error",
                "-f", "rawvideo", "-pixel_format", "bgra", "-video_size", f"{WIDTH}x{HEIGHT}",
                "-framerate", str(args.fps), "-i", str(raw), "-an", "-c:v", "ffv1",
                "-level", "3", "-pix_fmt", "bgr0", "-threads", "4", str(clip),
            ], check=True, timeout=180)
            probe = subprocess.run([
                ffprobe, "-v", "error", "-select_streams", "v:0", "-count_packets",
                "-show_entries", "stream=codec_name,width,height,r_frame_rate,nb_read_packets",
                "-of", "json", str(clip),
            ], check=True, capture_output=True, text=True, timeout=60)
            stream = json.loads(probe.stdout)["streams"][0]
            if (stream["codec_name"] != "ffv1" or stream["width"] != WIDTH
                    or stream["height"] != HEIGHT or Fraction(stream["r_frame_rate"]) != args.fps
                    or int(stream["nb_read_packets"]) != expected["frameCount"]):
                raise RuntimeError("encoded clip did not pass verification")
            if (sha256(project) != expected["projectSHA256"] or sha256(package) != expected["packageSHA256"]
                    or sha256(runtime) != runtime_hash):
                raise RuntimeError("a capture input changed during recording")
        except Exception:
            log = scratch / "provider.log"
            if log.is_file():
                os.replace(log, directory / "provider.log")
            raise
        manifest = {
            **expected,
            "status": "captured",
            "runtime": runtime.name,
            "title": json.loads(project.read_text(encoding="utf-8")).get("title", project_id),
            "packageFile": package.name,
            "systemAudioEnabled": False,
            "clip": clip.name,
            "clipBytes": clip.stat().st_size,
            "clipSHA256": sha256(clip),
            "cadence": cadence,
            "wallpaperAgentUnchanged": True,
        }
        result = scratch / "manifest.json"
        result.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
        os.replace(clip, directory / clip.name)
        os.replace(result, directory / result.name)
        os.replace(scratch / "provider.log", directory / "provider.log")
    return "captured"


def main() -> int:
    args = parse_arguments()
    try:
        ffmpeg, ffprobe = shutil.which("ffmpeg"), shutil.which("ffprobe")
        if not ffmpeg or not ffprobe:
            raise FileNotFoundError("ffmpeg and ffprobe are required on PATH")
        candidate = args.runtime or (STAGED_RUNTIME if STAGED_RUNTIME.is_dir() else DEFAULT_RUNTIME)
        runtime = resolve_runtime(candidate)
        args.assets = args.assets.expanduser().resolve(strict=True)
        args.workshop_root = args.workshop_root.expanduser().resolve(strict=True)
        if not args.assets.is_dir() or not args.workshop_root.is_dir():
            raise ValueError("expected directories for assets and Workshop content")
        args.output = args.output.expanduser().resolve()
        args.output.mkdir(mode=0o700, parents=True, exist_ok=True)

        failed = False
        with (
            (args.output / ".capture.lock").open("a") as lock,
            tempfile.TemporaryDirectory(prefix="keira-paired-sampler-") as build,
        ):
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError("a capture batch is already writing to this output directory") from None
            runtime, runtime_hash = pin_runtime(runtime, Path(build))
            sampler = Path(build) / "paired_iosurface_capture"
            subprocess.run([
                "xcrun", "clang", "-O2", str(SAMPLER_SOURCE), "-o", str(sampler),
                "-framework", "CoreFoundation", "-framework", "IOSurface",
            ], check=True, timeout=45)
            for project_id in dict.fromkeys(args.ids):
                try:
                    result = capture(args, project_id, runtime, runtime_hash, sampler, ffmpeg, ffprobe)
                    print(f"{project_id}: {result}", flush=True)
                except Exception as error:
                    print(f"{project_id}: {error}", file=sys.stderr, flush=True)
                    failed = True
        return 1 if failed else 0
    except Exception as error:
        print(f"capture_comparison_mac: {error}", file=sys.stderr)
        return 2


def handle_termination(_signal: int, _frame: object) -> None:
    raise KeyboardInterrupt


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, handle_termination)
    try:
        raise SystemExit(main())
    except KeyboardInterrupt:
        raise SystemExit(130) from None
