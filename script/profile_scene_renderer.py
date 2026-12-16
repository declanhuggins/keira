#!/usr/bin/env python3
"""Measure cold startup separately from steady-state Scene render throughput.

The profiler launches one isolated Keira provider at a time, waits for its
first rendered frame, gives it a configurable warm-up interval, and samples a
later measurement interval. It never talks to WallpaperAgent or terminates a
provider it did not launch.

The renderer's SCENE_GPU_TIMING completion handlers provide GPU execution time
and delivered command-buffer pace. macOS `top` samples the owned provider's CPU
and resident memory during the same steady interval. Two harmless live-provider
commands leave ordered markers in provider.log so shader compilation before
first-frame readiness cannot be confused with steady-state work.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import hashlib
import json
import math
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import time
from types import SimpleNamespace
import uuid

import export_scene_render as exporter


READY_MARKER = "[KEIRAProtocol] accepted set-user-properties-v1 count=0"
STEADY_MARKER = "[GUI-Profile] reset signpost CPU after first-frame warmup seconds="
GPU_TIMING = re.compile(
    r"\[GPU-Timing\] avg=([0-9.eE+-]+)ms samples=(\d+) pace=(\d+)fps"
)
HARD_DIAGNOSTIC = re.compile(
    r"\b(?:ERROR|FATAL)\b|failed to (?:load|render|compile)", re.IGNORECASE
)
SHADER_COMPILE = re.compile(r"\[WE\] shader compiled\b")
FRAME_ENCODERS = re.compile(
    r"\[PERF\] frame encoders render=(\d+)\s+blit=(\d+).*?"
    r"\| scene=(\d+)\s+material=(\d+)\s+materialCacheHits=(\d+)\s+"
    r"materialCacheMisses=(\d+)\s+effect=(\d+)\s+mask=(\d+)\s+other=(\d+)"
)
SCOPE_TIMING = re.compile(
    r"^\s+(\S+)\s+wall\s+([0-9.]+)\s+p50\s+([0-9.]+)\s+p95\s+([0-9.]+)"
    r"\s+cpu\s+([0-9.]+)\s+p50\s+([0-9.]+)\s+p95\s+([0-9.]+)"
    r"\s+stall\s+([0-9.]+)\s+\(\s*([0-9.]+)%\)\s+\(n=(\d+)\)$"
)


@dataclass(frozen=True)
class GpuWindow:
    average_ms: float
    samples: int
    pace_fps: int


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description=(
            "Profile Scene cold startup and steady render throughput in isolated, "
            "sequential provider processes."
        )
    )
    parser.add_argument("ids", nargs="+", help="Steam Workshop Scene project IDs")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--runtime", type=Path, default=exporter.DEFAULT_RUNTIME)
    parser.add_argument("--assets", type=Path, default=exporter.DEFAULT_ASSETS)
    parser.add_argument("--workshop-root", type=Path, default=exporter.DEFAULT_WORKSHOP)
    parser.add_argument(
        "--warmup-seconds",
        type=float,
        default=5.0,
        help="Seconds after first-frame readiness to exclude (default: 5)",
    )
    parser.add_argument(
        "--measure-seconds",
        type=float,
        default=15.0,
        help="Steady-state sampling duration (default: 15)",
    )
    parser.add_argument(
        "--max-fps",
        type=float,
        default=30.0,
        help="Provider target frame rate (default: 30)",
    )
    parser.add_argument(
        "--internal-scale",
        type=float,
        default=1.0,
        help=(
            "Fixed internal render scale. Values below 1 enable MetalFX Spatial "
            "upscaling; use 0.6 to compare the dynamic-resolution floor (default: 1)"
        ),
    )
    parser.add_argument(
        "--startup-timeout",
        type=float,
        default=45.0,
        help="Maximum seconds to wait for the first rendered frame (default: 45)",
    )
    parser.add_argument(
        "--cpu-scopes",
        action="store_true",
        help="Collect renderer per-scope CPU/wall/stall percentiles after warm-up",
    )
    parser.add_argument(
        "--effect-profile",
        action="store_true",
        help="Also write exit-time per-effect CPU/pixel accounting (adds overhead)",
    )
    parser.add_argument(
        "--effect-identity-elision",
        choices=(0, 1),
        type=int,
        default=1,
        help="Enable the fail-closed identity-effect elision policy (default: 1)",
    )
    parser.add_argument(
        "--material-prepass-cache-stable-rt",
        choices=(0, 1),
        type=int,
        default=1,
        help="Enable stable-RT material prepass reuse (default: 1)",
    )
    return parser.parse_args()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def percentile(values: list[float], fraction: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = max(0, math.ceil(fraction * len(ordered)) - 1)
    return ordered[min(index, len(ordered) - 1)]


def wait_owned(process: subprocess.Popen[bytes], seconds: float) -> None:
    deadline = time.monotonic() + max(0.0, seconds)
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"provider exited early with status {process.returncode}")
        time.sleep(min(0.1, max(0.0, deadline - time.monotonic())))


def send_command(process: subprocess.Popen[bytes], payload: dict[str, object]) -> None:
    if not process.stdin:
        raise RuntimeError("provider stdin is unavailable")
    process.stdin.write((json.dumps(payload, separators=(",", ":")) + "\n").encode())
    process.stdin.flush()


def wait_for_log_marker(
    path: Path,
    marker: str,
    process: subprocess.Popen[bytes],
    timeout: float = 5.0,
) -> None:
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"provider exited before log marker with status {process.returncode}")
        try:
            if marker in path.read_text(encoding="utf-8", errors="replace"):
                return
        except FileNotFoundError:
            pass
        time.sleep(0.05)
    raise TimeoutError(f"timed out waiting for provider log marker: {marker}")


def resolve_project(workshop_root: Path, requested_id: str) -> tuple[str, Path]:
    direct = workshop_root / requested_id / "project.json"
    candidates = [direct] if direct.is_file() else []
    if not candidates:
        for manifest_path in workshop_root.glob("*/project.json"):
            try:
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError):
                continue
            if str(manifest.get("workshopid", "")) == requested_id:
                candidates.append(manifest_path)
                break
    if not candidates:
        raise FileNotFoundError(f"project manifest not found for Workshop ID {requested_id}")
    project = candidates[0].resolve()
    manifest = json.loads(project.read_text(encoding="utf-8"))
    if str(manifest.get("type", "")).lower() != "scene":
        raise ValueError(f"project is not a Scene wallpaper: type={manifest.get('type')!r}")
    return project.parent.name, project


def provider_environment(
    args: argparse.Namespace,
    project: Path,
    status: Path,
    status_token: str,
    session: Path,
    session_token: str,
    dump_directory: Path,
) -> dict[str, str]:
    exporter_args = SimpleNamespace(
        assets=args.assets,
        audio_level=None,
        object_filter=None,
        diagnostic_frame=None,
        frame_stages=False,
        frame_after_object=None,
        parallax=None,
        property=[],
    )
    environment = exporter.provider_environment(
        exporter_args,
        project,
        status,
        status_token,
        session,
        session_token,
        dump_directory,
    )
    environment.update({
        "SCENE_GUI_MAX_FPS": f"{args.max_fps:g}",
        "SCENE_GUI_ADAPTIVE_FPS": "0",
        "SCENE_GPU_TIMING": "1",
        "SCENE_EFFECT_IDENTITY_ELISION": str(args.effect_identity_elision),
        "SCENE_MATERIAL_PREPASS_CACHE_STABLE_RT": str(
            args.material_prepass_cache_stable_rt
        ),
        "SCENE_GUI_PROFILE_READY_WARMUP_SECONDS": f"{args.warmup_seconds:g}",
        "SCENE_GUI_PROFILE_READY_MEASURE_SECONDS": f"{args.measure_seconds:g}",
    })
    metalfx_enabled = args.internal_scale < 0.999
    environment["KEIRA_SCENE_METALFX"] = "1" if metalfx_enabled else "0"
    environment["KEIRA_SCENE_METALFX_SCALE"] = f"{args.internal_scale:g}"
    # Profiling must describe the normal exporter path. In particular, do not
    # silently inherit expensive per-scope/effect instrumentation from a shell.
    for name in (
        "SCENE_SIGNPOST_CPU",
        "SCENE_OS_SIGNPOST",
        "SCENE_EFFECT_PROFILE",
        "SCENE_EFFECT_PROFILE_JSON",
        "SCENE_EFFECT_GPU_PROFILE",
        "SCENE_PROFILE_CAPTURE",
    ):
        environment.pop(name, None)
    if args.cpu_scopes:
        environment["SCENE_SIGNPOST_CPU"] = "1"
    if args.effect_profile:
        environment["SCENE_EFFECT_PROFILE"] = "1"
        environment["SCENE_EFFECT_PROFILE_JSON"] = str(
            args.current_output / "effect-profile.json"
        )
    return environment


def launch_top(pid: int, output: Path, measure_seconds: float) -> subprocess.Popen[bytes] | None:
    samples = max(2, int(math.floor(measure_seconds)))
    if samples < 2:
        return None
    handle = output.open("wb")
    process = subprocess.Popen(
        [
            "/usr/bin/top",
            "-l", str(samples),
            "-s", "1",
            "-pid", str(pid),
            "-stats", "pid,cpu,threads,mem,time,command",
        ],
        stdin=subprocess.DEVNULL,
        stdout=handle,
        stderr=subprocess.STDOUT,
    )
    # Keep the file alive for top, then let Popen own only the descriptor. The
    # duplicate inherited descriptor remains valid after this Python handle closes.
    handle.close()
    return process


def stop_owned_process(process: subprocess.Popen[bytes]) -> None:
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)


def parse_top(path: Path, pid: int) -> dict[str, object]:
    if not path.is_file():
        return {"samples": 0}
    rows: list[tuple[float, int, str]] = []
    row = re.compile(rf"^\s*{pid}\s+([0-9.]+)\s+(\d+)(?:/\d+)?\s+(\S+)")
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        match = row.match(line)
        if match:
            rows.append((float(match.group(1)), int(match.group(2)), match.group(3)))
    # top's first iteration is lifetime/cold-start biased. Subsequent samples
    # are interval CPU and belong to the marked steady-state window.
    if len(rows) > 1:
        rows = rows[1:]
    cpu = [value[0] for value in rows]
    return {
        "samples": len(rows),
        "cpuMeanPercent": round(statistics.fmean(cpu), 3) if cpu else None,
        "cpuMedianPercent": round(statistics.median(cpu), 3) if cpu else None,
        "cpuP95Percent": round(percentile(cpu, 0.95), 3) if cpu else None,
        "threadCountMedian": round(statistics.median(value[1] for value in rows), 3)
        if rows else None,
        "residentMemoryLast": rows[-1][2] if rows else None,
    }


def parse_provider_log(path: Path, max_fps: float) -> dict[str, object]:
    text = path.read_text(encoding="utf-8", errors="replace") if path.is_file() else ""
    ready_index = text.find(READY_MARKER)
    steady_index = text.find(STEADY_MARKER, max(0, ready_index))
    startup_text = text[:ready_index] if ready_index >= 0 else text
    warmup_text = (
        text[ready_index:steady_index]
        if ready_index >= 0 and steady_index >= ready_index
        else ""
    )
    steady_text = text[steady_index:] if steady_index >= 0 else ""
    windows = [
        GpuWindow(float(match.group(1)), int(match.group(2)), int(match.group(3)))
        for match in GPU_TIMING.finditer(steady_text)
    ]
    # The first rolling window after the marker can include work from just
    # before it. Excluding it makes the remaining windows wholly steady-state.
    if len(windows) > 1:
        windows = windows[1:]
    total_samples = sum(window.samples for window in windows)
    weighted_gpu_ms = (
        sum(window.average_ms * window.samples for window in windows) / total_samples
        if total_samples else None
    )
    paces = [float(window.pace_fps) for window in windows]
    budget_ms = 1000.0 / max_fps
    if weighted_gpu_ms is None:
        limit = "insufficient-data"
    elif weighted_gpu_ms >= budget_ms:
        limit = "gpu-over-target-budget"
    elif paces and statistics.fmean(paces) < max_fps * 0.9:
        limit = "not-gpu-budget-limited"
    else:
        limit = "target-paced"
    hard = [line.strip() for line in text.splitlines() if HARD_DIAGNOSTIC.search(line)]
    encoder_matches = list(FRAME_ENCODERS.finditer(steady_text))
    if not encoder_matches:
        encoder_matches = list(FRAME_ENCODERS.finditer(text))
    encoders: dict[str, int] | None = None
    if encoder_matches:
        values = [int(value) for value in encoder_matches[-1].groups()]
        encoders = dict(zip(
            (
                "render",
                "blit",
                "scene",
                "material",
                "materialCacheHits",
                "materialCacheMisses",
                "effect",
                "mask",
                "other",
            ),
            values,
        ))
    scopes: dict[str, object] = {}
    for line in text.splitlines():
        match = SCOPE_TIMING.match(line)
        if not match:
            continue
        scopes[match.group(1)] = {
            "wallMeanMs": float(match.group(2)),
            "wallP50Ms": float(match.group(3)),
            "wallP95Ms": float(match.group(4)),
            "cpuMeanMs": float(match.group(5)),
            "cpuP50Ms": float(match.group(6)),
            "cpuP95Ms": float(match.group(7)),
            "stallMeanMs": float(match.group(8)),
            "stallPercent": float(match.group(9)),
            "samples": int(match.group(10)),
        }
    return {
        "startupShaderCompiles": len(SHADER_COMPILE.findall(startup_text)),
        "warmupShaderCompiles": len(SHADER_COMPILE.findall(warmup_text)),
        "steadyShaderCompiles": len(SHADER_COMPILE.findall(steady_text)),
        "hardDiagnostics": hard,
        "steadyFrameEncoders": encoders,
        "gpuTiming": {
            "windowCount": len(windows),
            "completedFrameSamples": total_samples,
            "weightedAverageMs": round(weighted_gpu_ms, 3)
            if weighted_gpu_ms is not None else None,
            "targetFrameBudgetMs": round(budget_ms, 3),
            "paceMeanFps": round(statistics.fmean(paces), 3) if paces else None,
            "paceMedianFps": round(statistics.median(paces), 3) if paces else None,
            "paceP05Fps": round(percentile(paces, 0.05), 3) if paces else None,
            "paceP95Fps": round(percentile(paces, 0.95), 3) if paces else None,
            "classification": limit,
        },
        "scopeTiming": scopes,
    }


def profile_one(args: argparse.Namespace, requested_id: str, output: Path) -> dict[str, object]:
    directory_id, project = resolve_project(args.workshop_root, requested_id)
    runtime = exporter.resolve_runtime(args.runtime)
    project_output = output / requested_id
    project_output.mkdir(parents=True, exist_ok=True)
    for stale in (
        "provider-status.json",
        "provider.log",
        "top.log",
        "summary.json",
        "effect-profile.json",
    ):
        (project_output / stale).unlink(missing_ok=True)

    run_token = uuid.uuid4().hex
    status_token = uuid.uuid4().hex
    session_token = uuid.uuid4().hex + uuid.uuid4().hex
    session_directory = exporter.SESSION_ROOT / f"profile-{directory_id}-{run_token}"
    session = session_directory / "scene-session.json"
    session_directory.mkdir(parents=True, exist_ok=False)
    status = project_output / "provider-status.json"
    log = project_output / "provider.log"
    top_log = project_output / "top.log"
    args.current_output = project_output
    environment = provider_environment(
        args,
        project,
        status,
        status_token,
        session,
        session_token,
        project_output / "intermediate-render-targets",
    )

    before_agents = exporter.wallpaper_agent_pids()
    started = time.monotonic()
    process: subprocess.Popen[bytes] | None = None
    top_process: subprocess.Popen[bytes] | None = None
    summary: dict[str, object] = {
        "schemaVersion": 1,
        "projectID": requested_id,
        "projectDirectoryID": directory_id,
        "project": str(project),
        "projectSHA256": sha256(project),
        "runtime": str(runtime),
        "runtimeSHA256": sha256(runtime),
        "targetFPS": args.max_fps,
        "internalScale": args.internal_scale,
        "upscalePath": "metalfx-spatial" if args.internal_scale < 0.999 else "native",
        "effectIdentityElision": bool(args.effect_identity_elision),
        "materialPrepassCacheStableRT": bool(args.material_prepass_cache_stable_rt),
        "warmupSeconds": args.warmup_seconds,
        "measurementSeconds": args.measure_seconds,
        "status": "starting",
    }
    try:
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
            print(f"{requested_id}: launched owned provider PID {process.pid}", flush=True)
            provider_status = exporter.wait_for_json(status, process, args.startup_timeout)
            native_session = exporter.wait_for_json(session, process, 10.0)
            if provider_status.get("token") != status_token:
                raise RuntimeError("provider readiness token mismatch")
            if native_session.get("sessionToken") != session_token:
                raise RuntimeError("native IOSurface session token mismatch")
            ready = time.monotonic()
            summary["startupToFirstFrameSeconds"] = round(ready - started, 3)

            send_command(process, {"command": "set-user-properties-v1", "properties": {}})
            wait_for_log_marker(log, READY_MARKER, process)
            wait_for_log_marker(
                log,
                STEADY_MARKER,
                process,
                timeout=args.warmup_seconds + 5.0,
            )

            steady_started = time.monotonic()
            top_process = launch_top(process.pid, top_log, args.measure_seconds)
            try:
                exit_status = process.wait(timeout=args.measure_seconds + 5.0)
            except subprocess.TimeoutExpired as error:
                raise TimeoutError(
                    "provider did not finish its ready-relative measurement timer"
                ) from error
            if exit_status != 0:
                raise RuntimeError(
                    f"provider exited after measurement with status {exit_status}"
                )
            summary["steadyMeasurementActualSeconds"] = round(
                time.monotonic() - steady_started, 3
            )
            summary["status"] = "measured"
    except Exception as error:
        summary["status"] = "failed"
        summary["error"] = str(error)
    finally:
        if top_process is not None:
            stop_owned_process(top_process)
        if process is not None:
            stop_owned_process(process)
            summary["providerExitStatus"] = process.returncode
        shutil.rmtree(session_directory, ignore_errors=True)
        summary["wallpaperAgentPIDsBefore"] = before_agents
        summary["wallpaperAgentPIDsAfter"] = exporter.wallpaper_agent_pids()
        summary["wallpaperAgentUnchanged"] = (
            summary["wallpaperAgentPIDsBefore"] == summary["wallpaperAgentPIDsAfter"]
        )
        summary["totalWallSeconds"] = round(time.monotonic() - started, 3)
        parsed = parse_provider_log(log, args.max_fps)
        summary.update(parsed)
        summary["processSamples"] = parse_top(top_log, process.pid if process else -1)
        (project_output / "summary.json").write_text(
            json.dumps(summary, indent=2) + "\n", encoding="utf-8"
        )
    return summary


def main() -> int:
    args = parse_arguments()
    if args.warmup_seconds < 0 or args.measure_seconds < 3:
        print("profile_scene_renderer: warmup must be non-negative and measure >= 3s", file=sys.stderr)
        return 2
    if args.max_fps <= 0 or args.startup_timeout <= 0 or not 0.1 <= args.internal_scale <= 1.0:
        print(
            "profile_scene_renderer: max-fps/startup-timeout must be positive and "
            "internal-scale must be within 0.1...1",
            file=sys.stderr,
        )
        return 2
    args.output = args.output.expanduser().resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    args.runtime = args.runtime.expanduser().resolve()
    args.assets = args.assets.expanduser().resolve()
    args.workshop_root = args.workshop_root.expanduser().resolve()
    if not args.assets.is_dir():
        print(f"profile_scene_renderer: assets directory unavailable: {args.assets}", file=sys.stderr)
        return 2

    entries: list[dict[str, object]] = []
    for requested_id in args.ids:
        try:
            entry = profile_one(args, str(requested_id), args.output)
        except Exception as error:
            entry = {
                "schemaVersion": 1,
                "projectID": str(requested_id),
                "status": "failed",
                "error": str(error),
            }
        entries.append(entry)
        gpu = entry.get("gpuTiming", {})
        process = entry.get("processSamples", {})
        print(
            f"{requested_id}: {entry.get('status')} "
            f"startup={entry.get('startupToFirstFrameSeconds')}s "
            f"gpu={gpu.get('weightedAverageMs')}ms "
            f"pace={gpu.get('paceMeanFps')}fps "
            f"cpu={process.get('cpuMeanPercent')}%",
            flush=True,
        )

    aggregate = {
        "schemaVersion": 1,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "configuration": {
            "runtime": str(args.runtime),
            "targetFPS": args.max_fps,
            "internalScale": args.internal_scale,
            "cpuScopes": args.cpu_scopes,
            "effectProfile": args.effect_profile,
            "effectIdentityElision": bool(args.effect_identity_elision),
            "materialPrepassCacheStableRT": bool(args.material_prepass_cache_stable_rt),
            "warmupSeconds": args.warmup_seconds,
            "measurementSeconds": args.measure_seconds,
            "sequential": True,
        },
        "entries": entries,
    }
    summary_path = args.output / "profile-summary.json"
    summary_path.write_text(json.dumps(aggregate, indent=2) + "\n", encoding="utf-8")
    print(summary_path)
    failed = any(entry.get("status") != "measured" for entry in entries)
    diagnostics = any(entry.get("hardDiagnostics") for entry in entries)
    return 1 if failed or diagnostics else 0


if __name__ == "__main__":
    raise SystemExit(main())
