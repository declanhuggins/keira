#!/usr/bin/env python3
"""Measure first-frame latency while one owned Scene provider switches projects.

Unlike ``profile_scene_renderer.py``, this harness launches the provider once
and exercises Keira's capability-gated ``load-project-v1`` command. It never
contacts WallpaperAgent and only terminates the exact child it created.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import time
from types import SimpleNamespace
import uuid

import export_scene_render as exporter
from profile_scene_renderer import resolve_project


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Profile cold launch followed by same-process Scene switches."
    )
    parser.add_argument("ids", nargs="+", help="Workshop Scene IDs in switch order")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--runtime", type=Path, default=exporter.DEFAULT_RUNTIME)
    parser.add_argument("--assets", type=Path, default=exporter.DEFAULT_ASSETS)
    parser.add_argument("--workshop-root", type=Path, default=exporter.DEFAULT_WORKSHOP)
    parser.add_argument("--timeout", type=float, default=45.0)
    parser.add_argument("--output-scaling-mode", choices=(0, 1, 2), type=int, default=2)
    parser.add_argument("--compile-timing", action="store_true")
    return parser.parse_args()


def sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def send_command(process: subprocess.Popen[bytes], payload: dict[str, object]) -> None:
    if process.stdin is None:
        raise RuntimeError("provider stdin is unavailable")
    process.stdin.write((json.dumps(payload, separators=(",", ":")) + "\n").encode())
    process.stdin.flush()


def wait_for_status(
    path: Path,
    process: subprocess.Popen[bytes],
    status_token: str,
    request_token: str | None,
    timeout: float,
) -> dict[str, object]:
    deadline = time.monotonic() + timeout
    last_error: Exception | None = None
    while time.monotonic() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"provider exited early with status {process.returncode}")
        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
            if payload.get("token") != status_token or payload.get("pid") != process.pid:
                time.sleep(0.025)
                continue
            if payload.get("requestToken") != request_token:
                time.sleep(0.025)
                continue
            if payload.get("status") == "error":
                raise RuntimeError(str(payload.get("message") or "provider rejected Scene"))
            if payload.get("status") == "ready":
                return payload
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
            last_error = error
        time.sleep(0.025)
    suffix = f": {last_error}" if last_error else ""
    raise TimeoutError(f"timed out waiting for provider first-frame status{suffix}")


def provider_environment(
    args: argparse.Namespace,
    first_project: Path,
    status: Path,
    status_token: str,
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
    unused_session = args.output / "unused-native-session.json"
    environment = exporter.provider_environment(
        exporter_args,
        first_project,
        status,
        status_token,
        unused_session,
        uuid.uuid4().hex + uuid.uuid4().hex,
        args.output / "unused-render-target-dumps",
    )
    # This benchmark exercises the ordinary desktop provider surface so it
    # cannot disturb or depend upon the user's WallpaperAgent/native session.
    environment.pop("KEIRA_NATIVE_WALLPAPER_SESSION_PATH", None)
    environment.pop("KEIRA_NATIVE_WALLPAPER_SESSION_TOKEN", None)
    environment.pop("SCENE_DUMP_OBJECT_RT_DIR", None)
    for key in tuple(environment):
        if key.startswith("SCENE_GUI_PROFILE_"):
            environment.pop(key, None)
    if args.compile_timing:
        environment["SCENE_WE_COMPILE_TIMING"] = "1"
    return environment


def terminate_owned(process: subprocess.Popen[bytes]) -> None:
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=5)
    except subprocess.TimeoutExpired:
        process.kill()
        process.wait(timeout=5)


def main() -> int:
    args = parse_arguments()
    if args.timeout <= 0:
        raise SystemExit("profile_scene_switch: --timeout must be positive")
    args.output = args.output.expanduser().resolve()
    args.output.mkdir(parents=True, exist_ok=True)
    args.assets = args.assets.expanduser().resolve()
    args.workshop_root = args.workshop_root.expanduser().resolve()
    runtime = exporter.resolve_runtime(args.runtime)
    resolved = [resolve_project(args.workshop_root, requested_id) for requested_id in args.ids]
    projects = [project for _, project in resolved]
    status = args.output / "provider-status.json"
    log = args.output / "provider.log"
    status.unlink(missing_ok=True)
    log.unlink(missing_ok=True)
    status_token = uuid.uuid4().hex
    environment = provider_environment(args, projects[0], status, status_token)

    summary: dict[str, object] = {
        "schemaVersion": 1,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "runtime": str(runtime),
        "runtimeSHA256": sha256(runtime),
        "sequence": args.ids,
        "results": [],
    }
    process: subprocess.Popen[bytes] | None = None
    try:
        with log.open("wb") as log_handle:
            launched_at = time.monotonic()
            process = subprocess.Popen(
                [str(runtime)],
                cwd=args.assets.parent,
                env=environment,
                stdin=subprocess.PIPE,
                stdout=log_handle,
                stderr=subprocess.STDOUT,
            )
            initial = wait_for_status(
                status, process, status_token, request_token=None, timeout=args.timeout
            )
            results = summary["results"]
            assert isinstance(results, list)
            results.append({
                "projectID": args.ids[0],
                "mode": "cold-launch",
                "firstFrameSeconds": round(time.monotonic() - launched_at, 3),
                "providerPID": process.pid,
                "capabilities": initial.get("capabilities", []),
            })
            if "live-project-switch-v1" not in initial.get("capabilities", []):
                raise RuntimeError("provider does not advertise live-project-switch-v1")

            for project_id, project in zip(args.ids[1:], projects[1:]):
                request_token = uuid.uuid4().hex
                started_at = time.monotonic()
                send_command(process, {
                    "command": "load-project-v1",
                    "projectManifestPath": str(project),
                    "requestToken": request_token,
                    "properties": {},
                    "muted": True,
                    "outputScalingMode": args.output_scaling_mode,
                })
                ready = wait_for_status(
                    status,
                    process,
                    status_token,
                    request_token=request_token,
                    timeout=args.timeout,
                )
                results.append({
                    "projectID": project_id,
                    "mode": "warm-switch",
                    "firstFrameSeconds": round(time.monotonic() - started_at, 3),
                    "providerPID": process.pid,
                    "capabilities": ready.get("capabilities", []),
                })
                print(
                    f"{project_id}: warm first frame "
                    f"{results[-1]['firstFrameSeconds']}s PID={process.pid}",
                    flush=True,
                )
    except Exception as error:
        summary["error"] = str(error)
        return_code = 1
    else:
        return_code = 0
    finally:
        if process is not None:
            summary["providerPID"] = process.pid
            terminate_owned(process)
            summary["providerExitStatus"] = process.returncode
        summary_path = args.output / "switch-summary.json"
        summary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print(summary_path)
    return return_code


if __name__ == "__main__":
    raise SystemExit(main())
