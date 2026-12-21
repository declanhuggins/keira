#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Score a local MIT Release renderer against private 720p/30 stock Scene captures."""

from __future__ import annotations

import argparse
import csv
from io import StringIO
import json
from pathlib import Path
from statistics import mean
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image

from capture_comparison_windows import STOCK_PROJECTS
from export_scene_sequence import (DEFAULT_BUILD, FRAME_COUNT, ROOT, build_driver,
                                   digest, local_path, regular_input)

SIZE = (1280, 720)
FPS = 30
FRAME_BYTES = SIZE[0] * SIZE[1] * 4


def text(path, limit=64 << 10):
    with regular_input(local_path(path), limit) as (file, size):
        return file.read(size).decode("utf-8-sig")


def inputs(windows, scenes, name):
    if name not in STOCK_PROJECTS:
        raise ValueError("expected a stock Scene identifier")
    folder = local_path(windows / name)
    project = local_path(scenes / name / "project.json")
    meta = json.loads(text(folder / "manifest.json"))
    entry = json.loads(text(project, 16 << 20))
    if not isinstance(meta, dict) or not isinstance(entry, dict):
        raise ValueError(f"{name}: expected JSON objects")
    if (meta.get("id"), meta.get("width"), meta.get("height"), meta.get("fps")) != (name, *SIZE, FPS):
        raise ValueError(f"{name}: expected a matching 720p/30 capture")
    package = meta.get("packageFile")
    if (entry.get("type") != "scene" or package not in ("scene.json", name + ".json")
            or entry.get("file") != package):
        raise ValueError(f"{name}: expected the matching stock scene file")
    scene = local_path(project.with_name(package))
    # SceneArchive prefers a sibling package over loose JSON when both exist.
    if local_path(scene.with_suffix(".pkg")).exists():
        raise ValueError(f"{name}: unexpected package overriding stock scene")
    if (digest(project, 16 << 20) != meta.get("projectHash") or
            digest(scene, 64 << 20) != meta.get("packageHash")):
        raise ValueError(f"{name}: scene SHA-256 mismatch")

    count, start = meta.get("frames"), meta.get("readyDelaySeconds")
    if (type(count) is not int or not 1 <= count <= FRAME_COUNT or
            type(start) not in (float, int) or not 0 <= start < FRAME_COUNT / FPS):
        raise ValueError(f"{name}: invalid frame count or ready delay")
    reader = csv.reader(StringIO(text(folder / "timing.csv")), strict=True)
    if next(reader, []) != ["file", "time"]:
        raise ValueError(f"{name}: expected file,time header")
    groups = {}
    previous = -1
    total = 0
    for total, (file, timestamp) in enumerate(reader, 1):
        elapsed = float(timestamp)
        if (total > count or file != f"frame-{total:04d}.jpg" or
                not 0 <= elapsed < FRAME_COUNT / FPS or elapsed <= previous):
            raise ValueError(f"{name}: invalid timing row {total}")
        # Match wall time, including startup. Never search for a lower-error frame.
        index = round(FPS * (start + elapsed))
        if index >= FRAME_COUNT:
            raise ValueError(f"{name}: timestamp exceeds driver limit")
        groups.setdefault(index, []).append((local_path(folder / file), elapsed))
        previous = elapsed
    if total != count:
        raise ValueError(f"{name}: timing count differs from manifest")
    return project, meta, groups


def reference(path):
    with regular_input(path, 16 << 20) as (file, _), Image.open(file, formats=["JPEG"]) as image:
        if image.size != SIZE or image.mode != "RGB":
            raise ValueError(f"{path.name}: expected 720p RGB JPEG")
        return np.asarray(image, dtype=np.int16)


def measure(stream, groups):
    """Consume one BGRA frame per unique index and score every Windows sample."""
    rows = []
    prior = last = None
    for index, samples in groups.items():
        raw = stream.read(FRAME_BYTES)
        if len(raw) != FRAME_BYTES:
            raise RuntimeError(f"incomplete renderer frame {index}")
        rendered = np.asarray(Image.frombytes("RGB", SIZE, raw, "raw", "BGRX"), dtype=np.int16)
        for path, elapsed in samples:
            ref = reference(path)
            diff = np.abs(rendered - ref)
            within = (diff[:, :, 0] <= 10) & (diff[:, :, 1] <= 10) & (diff[:, :, 2] <= 10)
            rows.append([path.name, elapsed, index, float(diff.mean()), float(within.mean()),
                         None if prior is None else float(np.abs(ref - prior).mean()),
                         None if last is None else float(np.abs(rendered - last).mean())])
            prior, last = ref, rendered
    if stream.read(1):
        raise RuntimeError("unexpected trailing renderer output")
    return rows


def score(driver, assets, project, meta, groups):
    command = [driver, project, assets, ",".join(map(str, groups))]
    with subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE) as renderer:
        try:
            rows = measure(renderer.stdout, groups)
        finally:
            renderer.stdout.close()
        if renderer.wait():
            raise RuntimeError(f"{meta['id']}: renderer failed")
    return dict(name=meta["id"], start=meta["readyDelaySeconds"], frames=len(rows),
                mae=mean(r[3] for r in rows), within=mean(r[4] for r in rows), rows=rows)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--windows", type=Path, required=True, help="capture_comparison_windows.py --stock output")
    parser.add_argument("--scenes", type=Path, required=True, help="Copied stock scenes directory")
    parser.add_argument("--assets", type=Path, required=True, help="Copied shared assets directory")
    parser.add_argument("--build-root", type=Path, default=DEFAULT_BUILD, help="Trusted MIT Release build root")
    parser.add_argument("--output", type=Path, required=True, help="New private results directory")
    parser.add_argument("names", nargs="*", help="Stock Scene names, default all 14")
    args = parser.parse_args(argv)
    windows, scenes, assets, output = map(local_path, (args.windows, args.scenes, args.assets, args.output))
    if not assets.is_dir() or any(p in output.parents for p in (windows, scenes, assets, ROOT / "public")):
        raise ValueError("use local assets and a new private output directory outside the inputs and website")
    jobs = [inputs(windows, scenes, name) for name in dict.fromkeys(args.names or STOCK_PROJECTS)]
    output.mkdir(parents=True, mode=0o700, exist_ok=False)
    with tempfile.TemporaryDirectory(prefix="keira-stock-") as temp:
        driver = local_path(Path(temp) / "renderer")
        build_driver(args.build_root, driver)
        for job in jobs:
            result = score(driver, assets, *job)
            folder = output / result["name"]
            folder.mkdir()
            (folder / "result.json").write_text(json.dumps(result) + "\n")
            print(f"{result['name']} {result['frames']} frames  MAE {result['mae']:.4f}  "
                  f"within ±10 RGB {result['within']:.2%}", flush=True)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError, RuntimeError, subprocess.SubprocessError, csv.Error) as error:
        sys.exit(f"Stock scoring failed: {error}")
