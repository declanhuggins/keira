#!/usr/bin/env python3
"""Sample and compare already-running wallpaper apps on the same Mac."""

from __future__ import annotations

import argparse
from collections import defaultdict
import ctypes
from dataclasses import dataclass
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import platform
import re
import statistics
import subprocess
import sys
import time


SCHEMA_VERSION = 2  # v1 mislabeled raw Mach time as nanoseconds on Apple silicon.
COMPOSITOR = "compositor"
REQUIRED_WORKLOAD_FIELDS = (
    "host",
    "wallpaper",
    "wallpaperRevision",
    "state",
    "displayMode",
    "settings",
)


class RusageInfoV0(ctypes.Structure):
    # ABI from the macOS SDK's <sys/resource.h>, RUSAGE_INFO_V0.
    _fields_ = [
        ("uuid", ctypes.c_uint8 * 16),
        ("user_time", ctypes.c_uint64),
        ("system_time", ctypes.c_uint64),
        ("package_idle_wakeups", ctypes.c_uint64),
        ("interrupt_wakeups", ctypes.c_uint64),
        ("pageins", ctypes.c_uint64),
        ("wired_size", ctypes.c_uint64),
        ("resident_size", ctypes.c_uint64),
        ("physical_footprint", ctypes.c_uint64),
        ("start_abstime", ctypes.c_uint64),
        ("exit_abstime", ctypes.c_uint64),
    ]


@dataclass(frozen=True)
class Usage:
    start_abstime: int
    cpu_ns: int
    interrupt_wakeups: int
    package_idle_wakeups: int
    footprint_bytes: int


class MachTimebase(ctypes.Structure):
    _fields_ = [("numer", ctypes.c_uint32), ("denom", ctypes.c_uint32)]

    def nanoseconds(self, ticks: int) -> int:
        if not self.denom or not self.numer:
            raise ValueError("invalid Mach clock ratio")
        return ticks * self.numer // self.denom


class MacProcessSampler:
    def __init__(self) -> None:
        if sys.platform != "darwin":
            raise ValueError("process capture requires macOS")
        libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True)
        self.timebase = MachTimebase()
        libsystem.mach_timebase_info.argtypes = (ctypes.POINTER(MachTimebase),)
        if libsystem.mach_timebase_info(ctypes.byref(self.timebase)) != 0:
            raise ValueError("could not determine the Mach clock ratio")
        self.read_usage = libsystem.proc_pid_rusage
        self.read_usage.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.c_void_p)
        self.read_usage.restype = ctypes.c_int

    def read(self, pid: int) -> Usage:
        info = RusageInfoV0()
        if self.read_usage(pid, 0, ctypes.byref(info)) != 0:
            error = ctypes.get_errno()
            raise OSError(error, f"PID {pid}: {os.strerror(error)}")
        if info.exit_abstime:
            raise ValueError(f"PID {pid} exited during capture")
        return Usage(
            start_abstime=info.start_abstime,
            cpu_ns=self.timebase.nanoseconds(info.user_time + info.system_time),
            interrupt_wakeups=info.interrupt_wakeups,
            package_idle_wakeups=info.package_idle_wakeups,
            footprint_bytes=info.physical_footprint,
        )


def summarize(
    rows: list[dict[str, Usage]], roles: list[str], elapsed: float
) -> dict[str, float]:
    first, last = rows[0], rows[-1]
    cpu_delta = 0
    interrupt_delta = 0
    package_idle_delta = 0
    for role in roles:
        start = first[role]
        end = last[role]
        if any(row[role].start_abstime != start.start_abstime for row in rows):
            raise ValueError(f"{role} was replaced during capture")
        if (end.cpu_ns < start.cpu_ns
                or end.interrupt_wakeups < start.interrupt_wakeups
                or end.package_idle_wakeups < start.package_idle_wakeups):
            raise ValueError(f"{role} resource counters moved backward")
        cpu_delta += end.cpu_ns - start.cpu_ns
        interrupt_delta += end.interrupt_wakeups - start.interrupt_wakeups
        package_idle_delta += end.package_idle_wakeups - start.package_idle_wakeups

    footprints = [sum(row[role].footprint_bytes for role in roles) for row in rows]
    return {
        "cpuPercent": round(cpu_delta / (elapsed * 1e9) * 100, 3),
        "interruptWakeupsPerSecond": round(interrupt_delta / elapsed, 3),
        "packageIdleWakeupsPerSecond": round(package_idle_delta / elapsed, 3),
        "medianFootprintMiB": round(statistics.median(footprints) / (1024 ** 2), 3),
        "peakFootprintMiB": round(max(footprints) / (1024 ** 2), 3),
    }


def process(value: str) -> tuple[str, int]:
    match = re.fullmatch(r"([a-zA-Z][a-zA-Z0-9_-]*)=([1-9]\d{0,9})", value)
    if not match or int(match[2]) > 2**31 - 1:
        raise argparse.ArgumentTypeError("use ROLE=PID, for example scene=12345")
    return match[1], int(match[2])


def bounded_seconds(minimum: int, maximum: int, value: str) -> int:
    try:
        seconds = int(value)
    except ValueError:
        seconds = -1
    if not minimum <= seconds <= maximum:
        raise argparse.ArgumentTypeError(f"seconds must be an integer from {minimum} to {maximum}")
    return seconds


def read_json(path: Path) -> dict:
    value = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(value, dict):
        raise ValueError(f"{path} must contain a JSON object")
    return value


def write_json(path: Path, value: dict) -> None:
    with path.open("x", encoding="utf-8") as output:
        output.write(json.dumps(value, indent=2, allow_nan=False) + "\n")


def power_source() -> str:
    result = subprocess.run(
        ["/usr/bin/pmset", "-g", "batt"], capture_output=True, check=True, text=True,
        timeout=5,
    )
    match = re.search(r"Now drawing from '([^']+)'", result.stdout)
    if not match:
        raise ValueError("could not identify the current macOS power source")
    return match[1]


def sample(args: argparse.Namespace) -> dict:
    workload = read_json(args.workload)
    if any(not workload.get(key) for key in REQUIRED_WORKLOAD_FIELDS):
        fields = ", ".join(REQUIRED_WORKLOAD_FIELDS)
        raise ValueError(f"the workload manifest must specify {fields}")
    if not isinstance(workload["settings"], dict):
        raise ValueError("workload settings must be a JSON object")
    processes = dict(args.process)
    if len(processes) != len(args.process) or len(set(processes.values())) != len(processes):
        raise ValueError("process roles and PIDs must each be unique")
    app_roles = [role for role in processes if role != COMPOSITOR]
    if not app_roles:
        raise ValueError("include the main app and its renderer or WebKit processes")
    if args.output.exists():
        raise FileExistsError(f"capture already exists: {args.output}")
    fps = args.observed_fps
    if (fps is None) != (args.fps_method is None):
        raise ValueError("--observed-fps and --fps-method must be supplied together")
    if fps is not None and (not math.isfinite(fps) or fps < 0):
        raise ValueError("observed FPS must be finite and nonnegative")

    sampler = MacProcessSampler()
    # Probe permissions and PID identity before the wait.
    initial = {role: sampler.read(pid) for role, pid in processes.items()}
    source = power_source()
    print(f"Settling for {args.settle} s, then measuring for {args.duration} s.", file=sys.stderr)
    time.sleep(args.settle)
    started = time.monotonic()
    generated = datetime.now(timezone.utc).isoformat()
    rows = []
    previous = started
    for second in range(args.duration + 1):
        time.sleep(max(0.0, started + second - time.monotonic()))
        now = time.monotonic()
        if now - previous > 1.5:
            raise ValueError("sampling was interrupted; keep the Mac awake for a steady capture")
        rows.append({role: sampler.read(pid) for role, pid in processes.items()})
        previous = now
    elapsed = previous - started
    if source != power_source():
        raise ValueError("power source changed during capture")
    if any(initial[role].start_abstime != rows[0][role].start_abstime for role in processes):
        raise ValueError("a sampled process was replaced during settling")

    return {
        "schemaVersion": SCHEMA_VERSION,
        "sampledAt": generated,
        "app": args.app,
        "version": args.version,
        "platform": {
            "macOS": platform.mac_ver()[0],
            "kernel": platform.release(),
            "architecture": platform.machine(),
        },
        "powerSource": source,
        "workload": workload,
        "settleSeconds": args.settle,
        "requestedSampleSeconds": args.duration,
        "actualSampleSeconds": round(elapsed, 3),
        "footprintSampleCount": len(rows),
        "processes": {role: summarize(rows, [role], elapsed) for role in processes},
        "appTotals": summarize(rows, app_roles, elapsed),
        "observedFPS": fps,
        "fpsMethod": args.fps_method,
    }


def compare(captures: list[dict]) -> dict:
    match_fields = (
        "platform", "powerSource", "workload", "settleSeconds", "requestedSampleSeconds",
        "fpsMethod",
    )
    if len(captures) < 2:
        raise ValueError("provide at least one capture for each app")
    first = captures[0]
    first_has_compositor = COMPOSITOR in first["processes"]
    groups = defaultdict(list)
    for capture in captures:
        if capture["schemaVersion"] != SCHEMA_VERSION:
            raise ValueError("unsupported capture schema")
        for field in match_fields:
            if capture[field] != first[field]:
                raise ValueError(f"captures must match on {field}")
        if (COMPOSITOR in capture["processes"]) != first_has_compositor:
            raise ValueError("include compositor PID in all captures or omit it from all")
        groups[capture["app"]].append(capture)
    if set(groups) != {"keira", "wallpapermachine"}:
        raise ValueError("provide at least one capture for each app")

    result = {field: first[field] for field in match_fields}
    result["apps"] = {}
    for app, trials in sorted(groups.items()):
        versions = {trial["version"] for trial in trials}
        if len(versions) != 1:
            raise ValueError(f"use one {app} build per comparison")
        roles = set(trials[0]["processes"])
        if any(set(trial["processes"]) != roles for trial in trials[1:]):
            raise ValueError(f"{app} process roles vary between trials")
        metrics = [trial["appTotals"] for trial in trials]
        summary = {
            "version": trials[0]["version"],
            "trials": len(trials),
            "sampledAppProcesses": sorted(roles - {COMPOSITOR}),
            "appMedian": median_metrics(metrics),
        }
        if first_has_compositor:
            summary["compositorMedian"] = median_metrics(
                [trial["processes"][COMPOSITOR] for trial in trials]
            )
        if first["fpsMethod"]:
            summary["observedFPSMedian"] = round(
                statistics.median(trial["observedFPS"] for trial in trials), 3
            )
        result["apps"][app] = summary
    return result


def median_metrics(trials: list[dict]) -> dict:
    return {
        metric: round(statistics.median(trial[metric] for trial in trials), 3)
        for metric in trials[0]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("sample", help="sample an app and its active helpers by PID")
    capture.add_argument("--app", required=True, choices=("keira", "wallpapermachine"))
    capture.add_argument("--version", required=True, help="app build or commit being sampled")
    capture.add_argument("--workload", required=True, type=Path, help="matched workload JSON")
    capture.add_argument("--output", required=True, type=Path, help="new capture JSON file")
    capture.add_argument("--process", required=True, action="append", type=process,
                         help="repeat ROLE=PID; use compositor for optional WindowServer")
    capture.add_argument("--duration", default=30, type=lambda value: bounded_seconds(5, 600, value))
    capture.add_argument("--settle", default=10, type=lambda value: bounded_seconds(0, 600, value))
    capture.add_argument("--observed-fps", type=float, help="independently measured presentation rate")
    capture.add_argument("--fps-method", help="measurement tool and presentation-counting method")
    comparison = commands.add_parser("compare", help="summarize matched capture JSON files")
    comparison.add_argument("captures", nargs="+", type=Path)
    args = parser.parse_args()

    try:
        if args.command == "sample":
            write_json(args.output, sample(args))
            print(args.output)
        else:
            unique_paths = list(dict.fromkeys(path.resolve() for path in args.captures))
            result = compare([read_json(path) for path in unique_paths])
            print(json.dumps(result, indent=2, allow_nan=False))
    except (KeyError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"profile_desktop_playback: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
