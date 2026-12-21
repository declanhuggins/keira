#!/usr/bin/env python3
"""Capture installed Wallpaper Engine Scenes through an interactive Windows helper."""

import argparse
import base64
import csv
import json
import math
from pathlib import Path, PurePosixPath
import re
import secrets
import shutil
import subprocess
import sys
import tarfile
import tempfile
import time

SCRIPT = Path(__file__).with_suffix(".ps1")
SSH_OPTIONS = ["-q", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]
STOCK_PROJECTS = (
    "fantasticcar", "neon_sunset", "dna_fragment", "ricepod",
    "retro", "demon_core", "shimmering_particles", "razer_vortex",
    "arsenal", "beach", "razer_bedroom", "eagleflag", "deep_space", "dino_run",
)


def validate_projects(projects, stock):
    if stock:
        if not projects or any(project not in STOCK_PROJECTS for project in projects):
            raise ValueError("Choose stock Scenes from " + ", ".join(STOCK_PROJECTS))
    elif not projects or not all(re.fullmatch(r"[1-9][0-9]{0,19}", project) for project in projects):
        raise ValueError("Workshop IDs must be unsigned decimal integers")


def remote_powershell(host, source, timeout=60):
    encoded = base64.b64encode(
        ("$ErrorActionPreference='Stop'\n$ProgressPreference='SilentlyContinue'\n" + source).encode("utf-16-le")
    ).decode("ascii")
    result = subprocess.run(
        ["ssh", *SSH_OPTIONS, host, "powershell.exe", "-NoProfile", "-NonInteractive", "-EncodedCommand", encoded],
        text=True, capture_output=True, timeout=timeout,
    )
    if result.returncode:
        raise RuntimeError((result.stderr or result.stdout).strip() or f"SSH exited {result.returncode}")
    return result.stdout.strip()


def transfer(*args):
    subprocess.run(["scp", *SSH_OPTIONS, *map(str, args)], check=True, timeout=480)


def read_manifest(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def verified_capture(path, project, fps, seconds, renderer_hash=None):
    try:
        manifest = read_manifest(path / "manifest.json")
        if (manifest["id"], manifest["width"], manifest["height"], manifest["fps"], manifest["seconds"]) != (
            project, 1280, 720, fps, seconds
        ):
            return False
        if not all(re.fullmatch(r"[a-fA-F0-9]{64}", manifest[key]) for key in ("projectHash", "packageHash", "rendererHash")):
            return False
        if renderer_hash and manifest["rendererHash"].lower() != renderer_hash:
            return False
        if project in STOCK_PROJECTS:
            filename = f"{project}.json" if project in ("fantasticcar", "ricepod") else "scene.json"
            if manifest.get("packageFile") != filename:
                return False
        with (path / "timing.csv").open(newline="") as timing:
            rows = list(csv.DictReader(timing))
        if len(rows) != manifest["frames"] or len(rows) < math.ceil(fps * seconds * 0.65):
            return False
        previous = -1
        for index, row in enumerate(rows, 1):
            offset = float(row["time"])
            sample = path / f"frame-{index:04d}.jpg"
            if row["file"] != sample.name or not math.isfinite(offset) or previous >= offset or sample.stat().st_size < 256:
                return False
            previous = offset
        return previous >= seconds - 2
    except (OSError, ValueError, TypeError, KeyError):
        return False


def unpack_capture(archive, into, accepted):
    """Only unpack known frame/metadata files under a requested project."""
    with tarfile.open(archive) as tar:
        for member in tar:
            path = PurePosixPath(member.name)
            if member.isdir() and len(path.parts) == 1 and path.name in accepted:
                (into / path.name).mkdir(exist_ok=True)
                continue
            if (
                len(path.parts) != 2 or path.parts[0] not in accepted or not member.isfile()
                or not re.fullmatch(r"(?:manifest.json|timing.csv|frame-[0-9]{4}.jpg)", path.name)
                or not 0 < member.size <= 8 * 1024 * 1024
            ):
                raise ValueError(f"Unexpected Windows archive item: {member.name!r}")
            target = into.joinpath(*path.parts)
            target.parent.mkdir(exist_ok=True)
            with tar.extractfile(member) as data, target.open("xb") as output:
                shutil.copyfileobj(data, output)


def capture_batch(host, output, projects, fps, seconds, *, stock=False):
    validate_projects(projects, stock)
    task_name = "KEIRA-Comparison-" + secrets.token_hex(6)
    # This single run cookie scopes both cleanup and the Wallpaper Engine pop-out names.
    remote_root = f"$dir=Join-Path $env:TEMP '{task_name}'"
    root = remote_powershell(host, f"""
{remote_root}
if (Test-Path -LiteralPath $dir) {{ throw 'Capture folder collision.' }}
New-Item -ItemType Directory -Path $dir | Out-Null
$dir.Replace([char]92,[char]47)
""")
    if not re.fullmatch(r"[A-Za-z]:/[\w .()/-]+/" + re.escape(task_name), root):
        raise RuntimeError("Unexpected Windows output path")
    remote_path = f"{host}:{root}"
    registered = False
    try:
        with tempfile.TemporaryDirectory(prefix=".windows-", dir=output) as scratch:
            staging = Path(scratch)
            request = staging / "request.json"
            payload = {"ids": projects, "fps": fps, "seconds": seconds}
            if stock:
                payload["stock"] = True
            request.write_text(json.dumps(payload), encoding="utf-8")
            transfer(SCRIPT, request, f"{remote_path}/")
            remote_powershell(host, f"""
{remote_root}
$script=Join-Path $dir '{SCRIPT.name}'
$inputFile=Join-Path $dir 'request.json'
$tokens=$null; $errors=$null
$null=[System.Management.Automation.Language.Parser]::ParseFile($script,[ref]$tokens,[ref]$errors)
if ($errors.Count) {{ throw (($errors|ForEach-Object {{$_.Message}}) -join ' / ') }}
$command='-NoProfile -NonInteractive -WindowStyle Hidden -File "{{0}}" -RequestPath "{{1}}"' -f $script,$inputFile
$action=New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $command
$user = "$env:COMPUTERNAME" + [char]92 + "$env:USERNAME"
$principal=New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
$settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -ExecutionTimeLimit (New-TimeSpan -Seconds {int((seconds+70)*len(projects)+60)})
Register-ScheduledTask -TaskName '{task_name}' -Action $action -Principal $principal -Settings $settings | Out-Null
""")
            registered = True
            remote_powershell(host, f"Start-ScheduledTask -TaskName '{task_name}'")
            deadline = time.monotonic() + (seconds + 72) * len(projects)
            reported = set()
            while time.monotonic() < deadline:
                snapshot = json.loads(remote_powershell(host, f"""
{remote_root}
$summary=Join-Path $dir 'summary.json'
$task=Get-ScheduledTask -TaskName '{task_name}'
$info=Get-ScheduledTaskInfo -TaskName '{task_name}'
@{{
 state=[string]$task.State
 code=$info.LastTaskResult
 summary=$(if (Test-Path -LiteralPath $summary) {{
    try {{ Get-Content -LiteralPath $summary -Raw | ConvertFrom-Json }} catch {{ $null }}
 }})
}} | ConvertTo-Json -Depth 10 -Compress
"""))
                summary = snapshot.get("summary") or {}
                for record in summary.get("projects") or []:
                    if record["id"] in reported:
                        continue
                    reported.add(record["id"])
                    print(f"{record['id']}: {record['status']}" + (f" ({record['error']})" if record["error"] else ""), flush=True)
                if snapshot["state"] != "Running":
                    if summary:
                        break
                    if snapshot["code"] not in (267009, 267011):
                        raise RuntimeError(f"Windows capture task did not write a report (code {snapshot['code']}).")
                time.sleep(3)
            else:
                raise RuntimeError("Windows capture exceeded its time limit.")

            if summary.get("error"):
                print(f"Windows capture: {summary['error']}", file=sys.stderr)
            accepted = {
                record["id"] for record in summary.get("projects", [])
                if record["status"] == "complete" and record["id"] in projects
            }
            if accepted:
                quoted = ", ".join(f"'{project}'" for project in sorted(accepted))
                remote_powershell(host, f"""
{remote_root}
$selected=@({quoted})
tar.exe -cf (Join-Path $dir 'frames.tar') -C $dir @selected
if ($LASTEXITCODE -ne 0) {{ throw 'Windows frame archive failed.' }}
""", timeout=120)
                archive = staging / "frames.tar"
                transfer(f"{remote_path}/frames.tar", archive)
                unpack_capture(archive, staging, accepted)
                for project in sorted(accepted):
                    source = staging / project
                    if not verified_capture(source, project, fps, seconds):
                        raise RuntimeError(f"Windows capture for {project} did not pass local validation.")
                    destination = output / project
                    if destination.exists():
                        backup = staging / f"{project}.previous"
                        destination.rename(backup)
                        try:
                            source.rename(destination)
                        except OSError:
                            backup.rename(destination)
                            raise
                    else:
                        source.rename(destination)
            return summary
    finally:
        try:
            if registered:
                stop = f"""
$task=Get-ScheduledTask -TaskName '{task_name}' -ErrorAction SilentlyContinue
if ($task -and $task.State -eq 'Running') {{
    throw 'Capture still running; retained its task and scratch folder for cleanup.'
}}
if ($task) {{ Unregister-ScheduledTask -TaskName '{task_name}' -Confirm:$false }}
"""
            else:
                stop = ""
            remote_powershell(host, f"{stop}\n{remote_root}\nRemove-Item -LiteralPath $dir -Recurse -Force")
        except (RuntimeError, subprocess.SubprocessError) as error:
            print(f"Cleanup of {task_name}: {error}", file=sys.stderr)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", required=True, help="Windows SSH host or alias")
    parser.add_argument("--output", type=Path, required=True, help="Private local capture directory")
    parser.add_argument("--fps", type=int, choices=(24,30,60), default=30)
    parser.add_argument("--seconds", type=int, choices=range(2,31), help="Duration per scene (Workshop 10, stock 3)")
    parser.add_argument("--stock", action="store_true", help="Capture bundled Scenes by name (all 14 by default)")
    parser.add_argument("--resume", action="store_true", help="Reuse verified local captures with the requested duration and cadence")
    parser.add_argument("ids", nargs="*", help="Steam Workshop item IDs or, with --stock, names from " + ", ".join(STOCK_PROJECTS))
    args = parser.parse_args()
    if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.@-]*", args.host):
        parser.error("unsupported SSH host or alias")
    if args.seconds is None:
        args.seconds = 3 if args.stock else 10
    projects = list(dict.fromkeys(args.ids or (STOCK_PROJECTS if args.stock else ())))
    try:
        validate_projects(projects, args.stock)
    except ValueError as error:
        parser.error(str(error))
    output = args.output.resolve()
    output.mkdir(mode=0o700, parents=True, exist_ok=True)
    try:
        renderer_hash = None
        if args.resume:
            renderer_hash = remote_powershell(args.host, r"""
$engine=(Get-Process wallpaper64,wallpaper32 -ErrorAction SilentlyContinue | Where-Object {$_.SessionId -gt 0} | Select-Object -First 1).Path
if (!$engine) { throw 'Wallpaper Engine is not running on the Windows desktop.' }
(Get-FileHash -Algorithm SHA256 -LiteralPath $engine).Hash.ToLowerInvariant()
""")
            if not re.fullmatch(r"[a-f0-9]{64}", renderer_hash):
                raise RuntimeError("Could not identify the Windows Wallpaper Engine build.")
        pending = [
            project for project in projects
            if not args.resume or not verified_capture(output / project, project, args.fps, args.seconds, renderer_hash)
        ]
        if args.stock:
            summary = {"schemaVersion": 1, "projects": [], "error": None}
            for start in range(0, len(pending), 4):
                batch = capture_batch(args.host, output, pending[start:start+4], args.fps, args.seconds, stock=True)
                summary["projects"].extend(batch.get("projects") or [])
                if batch.get("error"):
                    summary["error"] = batch["error"]
                    break
        else:
            summary = capture_batch(args.host, output, pending, args.fps, args.seconds) if pending else {"projects": []}
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"Windows capture failed: {error}", file=sys.stderr)
        return 1

    if args.resume:
        summary["reused"] = [project for project in projects if project not in pending]
        summary["projects"].extend(
            {"id": project, "status": "reused", "error": None} for project in summary["reused"]
        )
    (output / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    latest = {project["id"]: project["status"] for project in summary.get("projects", [])}
    missing = [
        project for project in projects if (
            (project in pending and latest.get(project) != "complete")
            or not verified_capture(output / project, project, args.fps, args.seconds, renderer_hash)
        )
    ]
    if missing:
        print("Windows capture unavailable: " + ", ".join(missing), file=sys.stderr)
    return bool(missing)


if __name__ == "__main__":
    sys.exit(main())
