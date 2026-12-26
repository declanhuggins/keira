#!/usr/bin/env python3
"""Export Scene wallpaper frames without changing Keira's active wallpaper.

The exporter launches one isolated provider child and snapshots its IOSurface.
Use --candidate for Keira's MIT offscreen preview. Neither mode connects to
Keira's live SceneRuntimeManager session.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import uuid


HOME = Path.home()
REPOSITORY_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_WORKSHOP = (
    HOME / "Library/Application Support/Steam/steamapps/workshop/content/431960"
)
DEFAULT_ASSETS = (
    HOME / "Library/Application Support/Steam/steamapps/common/wallpaper_engine/assets"
)
RUNTIME_CANDIDATES = (
    REPOSITORY_ROOT / "dist/Keira.app/Contents/Helpers/KeiraSceneRenderer.app",
    REPOSITORY_ROOT
    / ".build/scene-renderer-standalone/Debug/output/KEIRASceneRenderer.app",
    REPOSITORY_ROOT
    / ".build/scene-renderer-standalone/Release/output/KEIRASceneRenderer.app",
)
DEFAULT_RUNTIME = next(
    (candidate for candidate in RUNTIME_CANDIDATES if candidate.is_dir()),
    RUNTIME_CANDIDATES[0],
)
CANDIDATE_RUNTIMES = tuple(
    REPOSITORY_ROOT / ".build/keira-renderer" / configuration / "output/KeiraSceneRenderer.app"
    for configuration in ("Release", "Debug")
)
SESSION_ROOT = (
    HOME
    / "Library/Containers/com.keiraengine.keira.wallpaper-extension/Data/Documents/videos"
)
SNAPSHOT_SOURCE = Path(__file__).with_name("snapshot_iosurface.m")


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Safely export frames and optional intermediate render targets from a Scene wallpaper."
    )
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--id", help="Steam Workshop project ID")
    source.add_argument("--project", type=Path, help="Path to a project.json file or its directory")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--candidate", action="store_true",
                        help="Use the MIT provider's offscreen preview without a native session")
    parser.add_argument("--width", type=int, help="Candidate preview width in pixels (default 1920)")
    parser.add_argument("--height", type=int, help="Candidate preview height in pixels (default 1080)")
    parser.add_argument(
        "--runtime",
        type=Path,
        help="Provider app or executable (defaults to the local build for the selected mode)",
    )
    parser.add_argument("--assets", type=Path, help="Shared assets directory (optional for --candidate)")
    parser.add_argument("--workshop-root", type=Path, default=DEFAULT_WORKSHOP)
    parser.add_argument("--offsets", type=float, nargs="+", default=[0.75, 2.5, 5.0])
    parser.add_argument("--max-pixels", type=int, default=1920,
                        help="Longest PNG edge after capture; use 0 to preserve native size")
    parser.add_argument("--object", dest="object_filter",
                        help="Dump matching object render targets by numeric ID or name substring")
    parser.add_argument("--diagnostic-frame", type=int,
                        help="Limit intermediate dumps to a zero-based provider frame")
    parser.add_argument("--frame-stages", action="store_true",
                        help="Dump scene framebuffer stages in addition to final frames")
    parser.add_argument("--frame-after-object", type=int,
                        help="Dump the scene framebuffer immediately after this object ID")
    parser.add_argument("--parallax", nargs=2, type=float, metavar=("X", "Y"),
                        help="Force centered parallax displacement for deterministic edge tests")
    parser.add_argument("--audio-level", type=float,
                        help="Feed a deterministic 0...1 audio spectrum instead of system audio")
    parser.add_argument("--property", action="append", default=[], metavar="NAME=VALUE",
                        help="Override a Wallpaper Engine user property (repeatable)")
    parser.add_argument("--keep-session", action="store_true",
                        help="Keep the isolated provider session descriptor after completion")
    args = parser.parse_args()
    if not args.candidate:
        if args.width is not None or args.height is not None:
            parser.error("--width and --height require --candidate")
        args.runtime = args.runtime or DEFAULT_RUNTIME
        args.assets = args.assets or DEFAULT_ASSETS
        return args

    unsupported = {
        "--object": args.object_filter is not None,
        "--diagnostic-frame": args.diagnostic_frame is not None,
        "--frame-stages": args.frame_stages,
        "--frame-after-object": args.frame_after_object is not None,
        "--parallax": args.parallax is not None,
        "--audio-level": args.audio_level is not None,
        "--keep-session": args.keep_session,
    }
    rejected = [name for name, present in unsupported.items() if present]
    if rejected:
        parser.error("--candidate does not support " + ", ".join(rejected))
    args.width = 1920 if args.width is None else args.width
    args.height = 1080 if args.height is None else args.height
    if not (320 <= args.width <= 8192 and 320 <= args.height <= 8192
            and args.width * args.height <= 33_554_432):
        parser.error("candidate dimensions must be 320...8192 with at most 33,554,432 pixels")
    if args.max_pixels < 0:
        parser.error("--max-pixels cannot be negative")
    # The provider accepts a maximum 3600-second profile including shutdown grace.
    if any(not math.isfinite(offset) or not 0 <= offset <= 3570 for offset in args.offsets):
        parser.error("candidate offsets must be between 0 and 3570 seconds")
    args.runtime = args.runtime or next(
        (path for path in CANDIDATE_RUNTIMES if path.is_dir()), CANDIDATE_RUNTIMES[0]
    )
    return args


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def wallpaper_agent_pids() -> list[int]:
    result = subprocess.run(
        ["pgrep", "-x", "WallpaperAgent"],
        text=True,
        capture_output=True,
        check=False,
    )
    return sorted(int(value) for value in result.stdout.split() if value.isdigit())


def resolve_project(args: argparse.Namespace) -> tuple[str, Path]:
    if args.id:
        project_id = str(args.id)
        project = args.workshop_root / project_id / "project.json"
    else:
        candidate = args.project.expanduser().resolve()
        project = candidate / "project.json" if candidate.is_dir() else candidate
        project_id = project.parent.name
    if not project.is_file():
        raise FileNotFoundError(f"project manifest not found: {project}")
    manifest = json.loads(project.read_text(encoding="utf-8"))
    if str(manifest.get("type", "")).lower() != "scene":
        raise ValueError(f"project is not a Scene wallpaper: type={manifest.get('type')!r}")
    return project_id, project


def resolve_runtime(candidate: Path) -> Path:
    runtime = candidate.expanduser().resolve()
    bundled_helper = runtime / "Contents/Helpers/KeiraSceneRenderer.app"
    if not bundled_helper.is_dir():
        bundled_helper = runtime / "Contents/Helpers/KEIRASceneRenderer.app"
    if bundled_helper.is_dir():
        runtime = bundled_helper
    if runtime.suffix == ".app":
        executable_directory = runtime / "Contents/MacOS"
        runtime = executable_directory / "KeiraSceneRenderer"
        if not runtime.is_file():
            runtime = executable_directory / "KEIRASceneRenderer"
    if not runtime.is_file() or not os.access(runtime, os.X_OK):
        raise FileNotFoundError(f"Scene runtime executable is unavailable: {runtime}")
    return runtime


def compile_snapshot_helper(output: Path) -> Path:
    if not SNAPSHOT_SOURCE.is_file():
        raise FileNotFoundError(f"snapshot source is unavailable: {SNAPSHOT_SOURCE}")
    tools_directory = output / ".tools"
    tools_directory.mkdir(parents=True, exist_ok=True)
    helper = tools_directory / "snapshot_iosurface"
    if helper.is_file() and helper.stat().st_mtime_ns >= SNAPSHOT_SOURCE.stat().st_mtime_ns:
        return helper
    command = [
        "xcrun", "clang", str(SNAPSHOT_SOURCE), "-o", str(helper),
        "-framework", "CoreFoundation",
        "-framework", "CoreGraphics",
        "-framework", "ImageIO",
        "-framework", "IOSurface",
    ]
    result = subprocess.run(command, text=True, capture_output=True, check=False)
    if result.returncode != 0:
        raise RuntimeError(f"could not compile IOSurface snapshot helper: {result.stderr.strip()}")
    return helper


def property_overrides(values: list[str]) -> dict[str, str]:
    parsed: dict[str, str] = {}
    for item in values:
        name, separator, value = item.partition("=")
        if not separator or not name or not name.replace("_", "a").isalnum():
            raise ValueError(f"invalid --property {item!r}; expected NAME=VALUE")
        parsed[name] = value
    return parsed


def preview_environment(args: argparse.Namespace, project: Path, status: Path, token: str) -> dict[str, str]:
    # Do not inherit a desktop session, input events, scripts, or provider overrides.
    environment = {
        "SCENE_GUI_PROJECT": str(project),
        "SCENE_GUI_MAX_FPS": "30",
        "SCENE_GUI_PROFILE_SECONDS": str(max(args.offsets) + 30),
        "KEIRA_SCENE_PROVIDER": "1",
        "KEIRA_SCENE_PROTOCOL_VERSION": "1",
        "KEIRA_SCENE_STATUS_TOKEN": token,
        "KEIRA_SCENE_STATUS_FILE": str(status),
        "KEIRA_SCENE_PREVIEW_SURFACE": "1",
        "KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS": "1",
        "KEIRA_SCENE_RENDITION_PIXEL_WIDTH": str(args.width),
        "KEIRA_SCENE_RENDITION_PIXEL_HEIGHT": str(args.height),
    }
    if args.assets:
        environment["KEIRA_SCENE_ASSETS_DIRECTORY"] = str(args.assets)
    for name, value in property_overrides(args.property).items():
        environment[f"SCENE_USER_PROPERTY_{name}"] = value
    return environment


def provider_environment(
    args: argparse.Namespace,
    project: Path,
    status: Path,
    status_token: str,
    session: Path,
    session_token: str,
    dump_directory: Path,
) -> dict[str, str]:
    environment = os.environ.copy()
    environment.update({
        "SCENE_GUI_PROJECT": str(project),
        "SCENE_GUI_MAX_FPS": "30",
        "SCENE_GUI_ADAPTIVE_FPS": "0",
        "SCENE_JS_RUNTIME": "1",
        "SCENE_NOWPLAYING_POLL": "0",
        "SCENE_NOWPLAYING_CATALOG_ARTWORK": "0",
        "SCENE_NOWPLAYING_DISABLE": "1",
        "SCENE_WALLPAPER_MUTED": "1",
        "SCENE_AUDIO_LIVE": "0",
        "SCENE_AUDIO_DISABLE": "0" if args.audio_level is not None else "1",
        "KEIRA_NATIVE_WALLPAPER_SESSION_PATH": str(session),
        "KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN": session_token,
        "SCENE_DUMP_OBJECT_RT_DIR": str(dump_directory),
    })
    provider_values = {
        "PROVIDER": "1",
        "ASSETS_DIRECTORY": str(args.assets.expanduser().resolve()),
        "OUTPUT_SCALING": "2",
        "INTERACTION": "0",
        "STATUS_FILE": str(status),
        "STATUS_TOKEN": status_token,
        "PROTOCOL_VERSION": "1",
        "METALFX": "0",
        "METALFX_SCALE": "1.0",
        "AGGRESSIVE_OPTIMIZATION": "0",
        "DISTORTION_QUALITY": "0",
        "MASK_QUALITY": "0",
        "MSAA": "1",
    }
    for suffix, value in provider_values.items():
        environment[f"KEIRA_SCENE_{suffix}"] = value

    if args.object_filter:
        environment["SCENE_DUMP_OBJECT_RT"] = args.object_filter
    if args.diagnostic_frame is not None:
        frame = str(max(0, args.diagnostic_frame))
        environment["SCENE_DUMP_OBJECT_RT_FRAME"] = frame
        environment["SCENE_DUMP_FRAME_STAGES_FRAME"] = frame
        environment["SCENE_DUMP_FRAME_AFTER_OBJECTS_FRAME"] = frame
    if args.frame_stages:
        environment["SCENE_DUMP_FRAME_STAGES"] = "1"
    if args.frame_after_object is not None:
        environment["SCENE_DUMP_FRAME_AFTER_OBJECTS"] = "1"
        environment["SCENE_DUMP_FRAME_AFTER_OBJECTS_ID"] = str(args.frame_after_object)
    if args.parallax:
        environment["SCENE_FORCE_DISP_X"] = str(args.parallax[0])
        environment["SCENE_FORCE_DISP_Y"] = str(args.parallax[1])
    if args.audio_level is not None:
        environment["SCENE_AUDIO_LEVEL"] = str(min(1.0, max(0.0, args.audio_level)))
    for name, value in property_overrides(args.property).items():
        environment[f"SCENE_USER_PROPERTY_{name}"] = value
    return environment


def wait_for_json(path: Path, process: subprocess.Popen[bytes], timeout: float,
                  *, allow_error_receipt: bool = False) -> dict:
    deadline = time.monotonic() + timeout
    last_error: Exception | None = None
    while time.monotonic() < deadline:
        if process.poll() is not None and not (allow_error_receipt and path.is_file()):
            raise RuntimeError(f"provider exited early with status {process.returncode}")
        try:
            message = json.loads(path.read_text(encoding="utf-8"))
            if message.get("status") != "starting":
                return message
            time.sleep(0.02)
        except (FileNotFoundError, json.JSONDecodeError) as error:
            last_error = error
            time.sleep(0.05)
    raise TimeoutError(f"timed out waiting for {path}: {last_error}")


def stop_owned_child(process: subprocess.Popen[bytes]) -> None:
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=3)


def capture_surface(helper: Path, surface_id: int, destination: Path, max_pixels: int) -> dict:
    result = subprocess.run(
        [str(helper), str(surface_id), str(destination)],
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode != 0:
        raise RuntimeError(f"IOSurface snapshot failed: {result.stderr.strip()}")
    if max_pixels > 0:
        resized = subprocess.run(
            ["/usr/bin/sips", "-Z", str(max_pixels), str(destination)],
            text=True,
            capture_output=True,
            check=False,
        )
        if resized.returncode != 0:
            raise RuntimeError(f"PNG resize failed: {resized.stderr.strip()}")
    return {
        "path": str(destination),
        "sourceDimensions": result.stdout.strip(),
        "bytes": destination.stat().st_size,
        "sha256": sha256(destination),
    }


def run(args: argparse.Namespace) -> dict:
    project_id, project = resolve_project(args)
    runtime = resolve_runtime(args.runtime)
    assets = args.assets.expanduser().resolve() if args.assets else None
    if assets is not None and not assets.is_dir():
        raise FileNotFoundError(f"Wallpaper Engine shared assets are unavailable: {assets}")
    args.assets = assets
    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    if args.candidate:
        with tempfile.TemporaryDirectory(prefix="keira-preview-") as scratch:
            return export(args, project_id, project, runtime, output, Path(scratch).resolve())
    return export(args, project_id, project, runtime, output, output)


def export(args: argparse.Namespace, project_id: str, project: Path, runtime: Path,
           output: Path, scratch: Path) -> dict:
    helper = compile_snapshot_helper(scratch)
    if args.candidate:
        status_token = str(uuid.uuid4())
        status = scratch / f"status-{uuid.uuid4()}.json"
    else:
        status_token = uuid.uuid4().hex
        session_token = uuid.uuid4().hex + uuid.uuid4().hex
        session_directory = SESSION_ROOT / f"diagnostic-{project_id}-{uuid.uuid4().hex}"
        session = session_directory / "scene-session.json"
        session_directory.mkdir(parents=True, exist_ok=False)
        status = output / "provider-status.json"
    log = output / "provider.log"
    dump_directory = output / "intermediate-render-targets"
    before_pids = wallpaper_agent_pids()
    started = time.time()
    summary: dict = {
        "schemaVersion": 1,
        "projectID": project_id,
        "project": str(project),
        "projectSHA256": sha256(project),
        "runtime": str(runtime),
        "runtimeSHA256": sha256(runtime),
        "assets": str(args.assets) if args.assets else None,
        "wallpaperAgentPIDsBefore": before_pids,
        "captures": [],
        "status": "starting",
    }
    if args.candidate:
        summary.update(renderer="candidate", captureMode="offscreen-preview",
                       previewWidth=args.width, previewHeight=args.height)
    process: subprocess.Popen[bytes] | None = None
    try:
        if args.candidate:
            environment = preview_environment(args, project, status, status_token)
        else:
            environment = provider_environment(
                args, project, status, status_token, session, session_token, dump_directory
            )
        with log.open("wb") as log_handle:
            process = subprocess.Popen(
                [str(runtime)],
                cwd=project.parent,
                env=environment,
                stdin=subprocess.PIPE,
                stdout=log_handle,
                stderr=subprocess.STDOUT,
            )
            summary["providerPID"] = process.pid
            provider_status = wait_for_json(status, process, 30, allow_error_receipt=args.candidate)
            if provider_status.get("token") != status_token:
                raise RuntimeError("provider readiness token mismatch")
            summary["providerStatus"] = provider_status
            if args.candidate:
                if provider_status.get("pid") != process.pid or provider_status.get("protocolVersion") != 1:
                    raise RuntimeError("candidate provider identity mismatch")
                if provider_status.get("status") != "ready":
                    raise RuntimeError(provider_status.get("message") or "candidate preview failed")
                surface_id = provider_status.get("previewSurfaceID")
            else:
                native_session = wait_for_json(session, process, 10)
                if native_session.get("sessionToken") != session_token:
                    raise RuntimeError("native IOSurface session token mismatch")
                surface_id = int(native_session.get("surfaceID", 0))
                summary["nativeSession"] = native_session
            if type(surface_id) is not int or not 0 < surface_id <= 0xFFFFFFFF:
                raise RuntimeError("provider did not publish a valid IOSurface")
            max_pixels = args.max_pixels
            if args.candidate and max_pixels >= max(args.width, args.height):
                max_pixels = 0  # sips -Z can enlarge smaller previews
            ready = time.monotonic()
            for index, offset in enumerate(sorted(set(args.offsets)), start=1):
                if offset < 0:
                    raise ValueError("capture offsets must not be negative")
                delay = ready + offset - time.monotonic()
                if delay > 0:
                    time.sleep(delay)
                if args.candidate and process.poll() is not None:
                    raise RuntimeError("candidate exited before capture")
                destination = output / f"frame-{index:02d}-{offset:.2f}s.png"
                capture = capture_surface(helper, surface_id, destination, max_pixels)
                if args.candidate and capture["sourceDimensions"] != f"{args.width}x{args.height}":
                    raise RuntimeError("candidate preview dimensions do not match the requested size")
                capture["offsetSeconds"] = offset
                summary["captures"].append(capture)
            summary["status"] = "captured"
    except Exception as error:
        summary["status"] = "failed"
        summary["error"] = str(error)
    finally:
        if process is not None:
            if args.candidate:
                # EOF requests an orderly stop. A bounded profile duration also
                # ends the preview if the parent disappears before closing stdin.
                if process.stdin:
                    process.stdin.close()
                try:
                    code = process.wait(timeout=12)
                    if code and summary["status"] != "failed":
                        summary.update(status="failed", error=f"candidate exited with status {code}")
                except subprocess.TimeoutExpired:
                    summary.update(status="failed", error="candidate did not exit after preview input closed")
            else:
                stop_owned_child(process)
            summary["providerExitStatus"] = process.returncode
        after_pids = wallpaper_agent_pids()
        summary["wallpaperAgentPIDsAfter"] = after_pids
        summary["wallpaperAgentUnchanged"] = before_pids == after_pids
        summary["durationSeconds"] = round(time.time() - started, 3)
        if not args.candidate:
            if not args.keep_session:
                shutil.rmtree(session_directory, ignore_errors=True)
            else:
                summary["keptSessionDirectory"] = str(session_directory)
        (output / "summary.json").write_text(
            json.dumps(summary, indent=2) + "\n", encoding="utf-8"
        )
    return summary


def main() -> int:
    args = parse_arguments()
    try:
        summary = run(args)
    except Exception as error:
        print(f"export_scene_render: {error}", file=sys.stderr)
        return 2
    print(json.dumps({
        "status": summary["status"],
        "captures": len(summary["captures"]),
        "wallpaperAgentUnchanged": summary["wallpaperAgentUnchanged"],
        "summary": str(args.output.expanduser().resolve() / "summary.json"),
    }))
    return 0 if summary["status"] == "captured" else 1


if __name__ == "__main__":
    raise SystemExit(main())
