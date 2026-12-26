#!/usr/bin/env python3
"""Prepare, resume and compare local, matched Mac playback measurements."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

import profile_desktop_playback as profile

APPS = ("keira", "wallpapermachine")
CONDITIONS = ("visible", "paused", "covered", "post-wake")
WORKLOADS = ("effects", "particles", "video", "web")
ORDER = (*APPS, *reversed(APPS), *APPS)


def cases():
    for workload in WORKLOADS:
        for state in CONDITIONS:
            yield f"{workload}-{state}"


def plan():
    jobs = len(ORDER) * len(list(cases()))
    print("Mac laptop | Keira vs WallpaperMachine | 3 paired rounds per case")
    print(" · ".join(WORKLOADS))
    print(" · ".join(CONDITIONS))
    print(f"{jobs} samples × 10 s settle + 30 s measurement = {jobs * 40 // 60} min minimum, plus setup.")
    print("Windows desktop | original Wallpaper Engine vs Keira | synchronized visual checkpoints")
    print("See docs/PLAYBACK_MEASUREMENTS.md for visual validation, unplugged and thermal runs.")


def digest(source):
    if source.is_symlink() or not source.is_file():
        raise ValueError("Use a regular package, media file or offline Web archive.")
    sha = hashlib.sha256()
    with source.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024**2), b""):
            sha.update(chunk)
    return sha.hexdigest()


def prepare(args):
    sha = digest(args.source)
    args.path.mkdir(mode=0o700, parents=True, exist_ok=True)
    for condition in CONDITIONS:
        folder = args.path / f"{args.workload}-{condition}"
        folder.mkdir(mode=0o700, exist_ok=True)
        manifest = {
            "host": args.machine, "wallpaper": args.workload, "wallpaperRevision": sha,
            "state": condition, "displayMode": args.display,
            "settings": {"targetFPS": 30, "internalScale": 1.0, "speed": 1.0,
                         "scaling": "fill", "properties": "defaults", "audioResponse": False,
                         "mediaIntegration": False, "pointer": "stationary, interaction off",
                         "sharedAssets": args.assets, "lowPowerMode": False}
        }
        file = folder / "workload.json"
        if file.exists():
            if profile.read_json(file) != manifest:
                raise ValueError(f"Workload changed. Create a new run for {folder.name}.")
        else:
            profile.write_json(file, manifest)
        print(folder)


def samples(folder):
    return [(app, folder / f"{i+1}-{app}.json") for i, app in enumerate(ORDER)]


def validate_sample(args):
    folder = args.path / args.case
    args.workload = folder / "workload.json"
    if not args.workload.exists():
        raise ValueError("Prepare the workload before recording.")
    if "host" not in dict(args.process):
        raise ValueError("Include the app host PID.")
    if args.case.startswith(("effects-", "particles-")) and args.app == "keira" and "scene" not in dict(args.process):
        raise ValueError("Include the Keira Scene provider PID.")
    if digest(args.source) != profile.read_json(args.workload)["wallpaperRevision"]:
        raise ValueError("Different wallpaper revision.")
    return folder


def record(args):
    folder = validate_sample(args)
    for app, path in samples(folder):
        if path.exists():
            continue
        if args.app != app:
            raise ValueError(f"Next sample is {path.name}. Activate only {app} and verify the condition first.")
        args.output = path
        args.settle, args.duration = 10, 30
        result = profile.sample(args)
        previous = [profile.read_json(p) for _, p in samples(folder) if p.exists()]
        if previous:
            profile.compare([*previous, result])
        profile.write_json(path, result)
        print(path)
        return
    raise ValueError("All six samples already exist.")


def soak(args):
    """One hour of passive measurements. Keep partial results if a process exits."""
    folder = validate_sample(args) / f"soak-{args.app}-{time.time_ns()}"
    folder.mkdir(mode=0o700)
    initial = None
    sampler = profile.MacProcessSampler()
    pids = [pid for _, pid in args.process]

    def identity():
        return [sampler.read(pid).start_abstime for pid in pids]

    original = identity()
    print(f"Recording six 10-minute intervals under {folder}", flush=True)
    for index in range(6):
        if identity() != original:
            raise ValueError("A measured process was replaced between samples. Start a fresh run.")
        args.settle, args.duration = (10 if not index else 0), 600
        args.output = folder / f"{index+1}.json"
        result = profile.sample(args)
        if initial and any(result[key] != initial[key] for key in ("powerSource", "platform", "workload")):
            raise ValueError("Machine, power or workload changed. Preserving earlier intervals.")
        if identity() != original:
            raise ValueError("Process ownership changed during measurement.")
        profile.write_json(args.output, result)
        initial = result
        print(args.output, flush=True)


def report(path):
    result = {}
    for case in cases():
        pairs = samples(path / case)
        missing = [file.name for _, file in pairs if not file.is_file()]
        if missing:
            result[case] = {"next": missing[0], "remaining": len(missing)}
        else:
            result[case] = profile.compare([profile.read_json(file) for _, file in pairs])
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("plan")
    create = commands.add_parser("prepare")
    sample = commands.add_parser("sample")
    long_run = commands.add_parser("soak", help="Record one app and condition for one hour")
    summary = commands.add_parser("report")
    for sub in (create, sample, long_run, summary):
        sub.add_argument("path", type=Path, help="Private output directory outside the repo")
    for sub in (create, sample, long_run):
        sub.add_argument("--source", type=Path, required=True)
    create.add_argument("--workload", required=True, choices=WORKLOADS)
    create.add_argument("--machine", required=True, help="Local machine alias, never a serial number")
    create.add_argument("--display", required=True)
    create.add_argument("--assets", required=True, help="Matched asset build or 'none'")
    for sub in (sample, long_run):
        sub.add_argument("--case", choices=list(cases()), required=True)
        sub.add_argument("--app", choices=APPS, required=True)
        sub.add_argument("--version", required=True)
        sub.add_argument("--process", type=profile.process, action="append", required=True)
    long_run.set_defaults(observed_fps=None, fps_method=None)
    sample.add_argument("--observed-fps", type=float)
    sample.add_argument("--fps-method")
    args = parser.parse_args()
    if args.command == "plan":
        plan()
        return
    if args.path.resolve().is_relative_to(Path(__file__).resolve().parents[1]):
        parser.error("Keep measurements outside source control.")
    if args.command == "prepare":
        prepare(args)
    elif args.command == "soak":
        soak(args)
    elif args.command == "sample":
        record(args)
    else:
        print(json.dumps(report(args.path), indent=2, allow_nan=False))


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, KeyError) as error:
        sys.exit(str(error))
