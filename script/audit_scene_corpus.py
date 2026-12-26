#!/usr/bin/env python3
"""Capture a Wallpaper Engine Scene corpus and aggregate hard diagnostics.

The runner is intentionally sequential. Launching multiple Metal providers at
once makes performance observations noisy and can create memory pressure that a
normal Keira session never experiences.
"""

from __future__ import annotations

import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess
import sys


HOME = Path.home()
SCRIPT_DIRECTORY = Path(__file__).resolve().parent
DEFAULT_WORKSHOP_ROOT = (
    HOME / "Library/Application Support/Steam/steamapps/workshop/content/431960"
)
HARD_DIAGNOSTIC = re.compile(
    r"\b(?:ERROR|FATAL)\b|failed to (?:load|render|compile)",
    re.IGNORECASE,
)


def parse_arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Sequentially capture Scene wallpapers and aggregate renderer diagnostics."
    )
    parser.add_argument("ids", nargs="+", help="Steam Workshop project IDs")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--workshop-root", type=Path, default=DEFAULT_WORKSHOP_ROOT)
    parser.add_argument("--runtime", type=Path)
    parser.add_argument("--assets", type=Path)
    parser.add_argument("--offsets", type=float, nargs="+", default=[0.75, 2.5])
    parser.add_argument("--max-pixels", type=int, default=1280)
    return parser.parse_args()


def read_project(project: Path) -> dict[str, object] | None:
    try:
        manifest = json.loads(project.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    return manifest if isinstance(manifest, dict) else None


def resolve_project_directory(
    workshop_root: Path, requested_id: str
) -> tuple[str, dict[str, object] | None]:
    direct_manifest = read_project(workshop_root / requested_id / "project.json")
    if direct_manifest is not None:
        return requested_id, direct_manifest

    # Steam normally names content directories after the Workshop item, but
    # copied/migrated libraries occasionally retain a stale folder ID. The
    # manifest's workshopid remains authoritative for a requested corpus item.
    for project in workshop_root.glob("*/project.json"):
        manifest = read_project(project)
        if manifest is not None and str(manifest.get("workshopid", "")) == requested_id:
            return project.parent.name, manifest
    return requested_id, None


def hard_diagnostics(log_path: Path) -> list[str]:
    if not log_path.is_file():
        return []
    matches: list[str] = []
    for line in log_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if HARD_DIAGNOSTIC.search(line):
            matches.append(line.strip())
    return matches


def write_summary(path: Path, entries: list[dict[str, object]]) -> None:
    captured = sum(entry.get("status") == "captured" for entry in entries)
    failed = sum(entry.get("status") == "failed" for entry in entries)
    skipped = len(entries) - captured - failed
    diagnostic_count = sum(len(entry.get("hardDiagnostics", [])) for entry in entries)
    summary = {
        "schemaVersion": 1,
        "generatedAt": datetime.now(timezone.utc).isoformat(),
        "counts": {
            "requested": len(entries),
            "captured": captured,
            "failed": failed,
            "skipped": skipped,
            "hardDiagnostics": diagnostic_count,
        },
        "entries": entries,
    }
    temporary_path = path.with_suffix(".json.tmp")
    temporary_path.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    temporary_path.replace(path)


def main() -> int:
    args = parse_arguments()
    output = args.output.expanduser().resolve()
    output.mkdir(parents=True, exist_ok=True)
    workshop_root = args.workshop_root.expanduser().resolve()
    exporter = SCRIPT_DIRECTORY / "export_scene_render.py"
    entries: list[dict[str, object]] = []

    for project_id in args.ids:
        project_id = str(project_id).strip()
        entry: dict[str, object] = {"projectID": project_id}
        directory_id, manifest = resolve_project_directory(workshop_root, project_id)
        if manifest is None:
            entry.update(status="failed", reason="project manifest is missing or malformed")
            entries.append(entry)
            write_summary(output / "corpus-summary.json", entries)
            print(f"{project_id}: failed (manifest unavailable)", flush=True)
            continue
        kind = str(manifest.get("type", "")).lower()
        if directory_id != project_id:
            entry["projectDirectoryID"] = directory_id
        if kind != "scene":
            entry.update(status="skipped", reason=f"project type is {kind or 'unknown'}")
            entries.append(entry)
            write_summary(output / "corpus-summary.json", entries)
            print(f"{project_id}: skipped ({kind or 'unknown'})", flush=True)
            continue

        capture_directory = output / project_id
        command = [
            str(exporter),
            "--id",
            directory_id,
            "--workshop-root",
            str(workshop_root),
            "--output",
            str(capture_directory),
            "--max-pixels",
            str(args.max_pixels),
            "--offsets",
            *(str(offset) for offset in args.offsets),
        ]
        if args.runtime is not None:
            command.extend(["--runtime", str(args.runtime.expanduser().resolve())])
        if args.assets is not None:
            command.extend(["--assets", str(args.assets.expanduser().resolve())])

        result = subprocess.run(command, text=True, capture_output=True, check=False)
        summary_path = capture_directory / "summary.json"
        diagnostics = hard_diagnostics(capture_directory / "provider.log")
        entry["hardDiagnostics"] = diagnostics
        if result.returncode == 0 and summary_path.is_file():
            capture_summary = json.loads(summary_path.read_text(encoding="utf-8"))
            entry.update(
                status="captured",
                captures=len(capture_summary.get("captures", [])),
                durationSeconds=capture_summary.get("durationSeconds"),
                runtimeSHA256=capture_summary.get("runtimeSHA256"),
                wallpaperAgentUnchanged=capture_summary.get("wallpaperAgentUnchanged"),
                summary=str(summary_path),
            )
            print(
                f"{project_id}: captured ({len(diagnostics)} hard diagnostics)",
                flush=True,
            )
        else:
            error = result.stderr.strip() or result.stdout.strip() or "capture failed"
            entry.update(status="failed", reason=error[-2000:])
            print(f"{project_id}: failed", flush=True)
        entries.append(entry)
        write_summary(output / "corpus-summary.json", entries)

    has_failures = any(entry.get("status") == "failed" for entry in entries)
    has_hard_diagnostics = any(entry.get("hardDiagnostics") for entry in entries)
    print(output / "corpus-summary.json")
    return 1 if has_failures or has_hard_diagnostics else 0


if __name__ == "__main__":
    sys.exit(main())
