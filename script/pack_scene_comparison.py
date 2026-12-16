#!/usr/bin/env python3
"""Make single-clock KEIRA/Wallpaper Engine videos from matching native captures."""

from __future__ import annotations

import argparse
import bisect
from concurrent.futures import ProcessPoolExecutor
import csv
from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
from statistics import median
import subprocess
import sys
from tempfile import TemporaryDirectory


WIDTH, HEIGHT = 1280, 720
ANALYSIS_WIDTH, ANALYSIS_HEIGHT = 96, 54
PIXELS = ANALYSIS_WIDTH * ANALYSIS_HEIGHT
ALGORITHM = 1
MEDIA = ("paired.mp4", "keira.webp", "wallpaper-engine.webp")


@dataclass(frozen=True)
class WindowsFrame:
    time: float
    path: Path


def arguments() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--mac", type=Path, required=True, help="Directory of Mac capture ID folders")
    parser.add_argument("--windows", type=Path, required=True, help="Directory of Windows capture ID folders")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--fps", type=int, default=30, choices=(24, 25, 30, 48, 50, 60))
    parser.add_argument("--seconds", type=float, default=9)
    parser.add_argument("--jobs", type=int, default=2, help="Number of comparisons to pack concurrently")
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("ids", metavar="ID", nargs="+")
    args = parser.parse_args()
    if not math.isfinite(args.seconds) or not 3 <= args.seconds <= 60:
        parser.error("--seconds must be between 3 and 60")
    if not 1 <= args.jobs <= 8:
        parser.error("--jobs must be between 1 and 8")
    if any(not re.fullmatch(r"[1-9][0-9]{0,18}", workshop_id) for workshop_id in args.ids):
        parser.error("expected numeric Workshop IDs")
    return args


def read_json(path: Path) -> dict | list:
    return json.loads(path.read_text(encoding="utf-8-sig"))


def sha256(path: Path) -> str:
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        while block := stream.read(1024 * 1024):
            digest.update(block)
        return digest.hexdigest()


def windows_manifest(windows_root: Path, workshop_id: str) -> dict:
    local = windows_root / workshop_id / "manifest.json"
    if local.exists():
        return read_json(local)
    batch = read_json(windows_root / "manifest.json")
    rows = batch if isinstance(batch, list) else batch.get("captures", [batch])
    for row in rows:
        if str(row.get("id", row.get("projectID"))) == workshop_id:
            return row
    raise ValueError("Windows manifest lacks this Workshop ID")


def source_hash(record: dict, *aliases: str) -> str:
    value = next((record[key] for key in aliases if key in record), "")
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", value):
        raise ValueError(f"capture lacks a valid {aliases[0]}")
    return value.lower()


def match_sources(mac: dict, windows: dict) -> dict[str, str]:
    result = {}
    for aliases in (("projectSHA256", "projectHash"), ("packageSHA256", "packageHash", "sourcePackageSHA256")):
        mac_value = source_hash(mac, *aliases)
        if mac_value != source_hash(windows, *aliases):
            raise ValueError(f"Windows and Keira {aliases[0]} differ. Update the Workshop project on both machines.")
        result[aliases[0]] = mac_value
    return result


def windows_frames(path: Path) -> list[WindowsFrame]:
    frames = []
    with (path / "timing.csv").open(encoding="utf-8-sig", newline="") as source:
        for row in csv.DictReader(source):
            name = row["file"]
            if not re.fullmatch(r"frame-[0-9]+\.jpg", name):
                raise ValueError("invalid captured frame filename")
            time = float(row["time"])
            frame = path / name
            if not math.isfinite(time) or time < 0 or (frames and time <= frames[-1].time):
                raise ValueError("frame timestamps must increase")
            if frame.is_symlink() or not frame.is_file():
                raise ValueError(f"missing frame {name}")
            frames.append(WindowsFrame(time, frame))
    if len(frames) < 2:
        raise ValueError("Windows capture lacks usable frames")
    return frames


def normalize_windows(frames: list[WindowsFrame], destination: Path, fps: int) -> int:
    """Choose one real Windows screenshot nearest each timestamp, without blending."""
    timestamps = [frame.time - frames[0].time for frame in frames]
    count = round(timestamps[-1] * fps) + 1
    destination.mkdir()
    for index in range(count):
        time = index / fps
        next_index = bisect.bisect_left(timestamps, time)
        candidates = (max(0, next_index - 1), min(next_index, len(frames) - 1))
        source_index = min(candidates, key=lambda candidate: abs(timestamps[candidate] - time))
        (destination / f"{index:05d}.jpg").symlink_to(frames[source_index].path.resolve())
    return count


def ffmpeg(*args: object, capture: bool = False) -> bytes:
    process = subprocess.run(
        ["ffmpeg", "-nostdin", "-hide_banner", "-loglevel", "error", "-y", *(str(arg) for arg in args)],
        capture_output=True,
        check=False,
    )
    if process.returncode:
        raise RuntimeError(process.stderr.decode(errors="replace").strip() or "ffmpeg failed")
    return process.stdout if capture else b""


def analysis_frames(fps: int, *inputs: object) -> list[bytes]:
    raw = ffmpeg(
        *inputs, "-map", "0:v:0",
        "-vf", f"fps={fps},scale={ANALYSIS_WIDTH}:{ANALYSIS_HEIGHT}:flags=area,format=gray",
        "-f", "rawvideo", "-", capture=True,
    )
    if not raw or len(raw) % PIXELS:
        raise ValueError("incomplete analysis frames")
    return [raw[index : index + PIXELS] for index in range(0, len(raw), PIXELS)]


def mean_image(frames: list[bytes]) -> list[float]:
    samples = frames[:: max(1, len(frames) // 30)]
    return [sum(pixel) / len(samples) for pixel in zip(*samples)]


def edge(image: list[float], pixel: int) -> float:
    return abs(image[pixel + 1] - image[pixel]) + abs(image[pixel + ANALYSIS_WIDTH] - image[pixel])


def spatial_registration(mac: list[bytes], windows: list[bytes]) -> tuple[int, int]:
    """Estimate small viewport displacement for scoring only."""
    left, right = mean_image(mac), mean_image(windows)
    left_edge = [edge(left, pixel) for pixel in range(PIXELS - ANALYSIS_WIDTH)]
    right_edge = [edge(right, pixel) for pixel in range(PIXELS - ANALYSIS_WIDTH)]
    points = [y * ANALYSIS_WIDTH + x for y in range(4, ANALYSIS_HEIGHT - 4, 2)
              for x in range(4, ANALYSIS_WIDTH - 4, 2)]
    shifts = [(x, y) for y in range(-2, 3) for x in range(-2, 3)]
    return min(shifts, key=lambda shift: (
        sum(abs(left_edge[point] - right_edge[point + shift[0] + shift[1] * ANALYSIS_WIDTH])
            for point in points),
        abs(shift[0]) + abs(shift[1]),
    ))


def feature_points(mac: list[bytes], windows: list[bytes], shift: int, lag: int) -> list[tuple[int, int]]:
    """Keep moving features from multiple tiles, so one high-motion area cannot dominate."""
    def activity(frames: list[bytes], point: int) -> float:
        return sum(abs(frames[t + lag][point] - frames[t][point])
                   for t in range(0, len(frames) - lag, 5)) / len(frames)

    selected = []
    for top in range(4, ANALYSIS_HEIGHT - 4, 8):
        for left in range(4, ANALYSIS_WIDTH - 4, 12):
            tile = []
            for y in range(top, min(top + 8, ANALYSIS_HEIGHT - 4), 2):
                for x in range(left, min(left + 12, ANALYSIS_WIDTH - 4), 2):
                    point = y * ANALYSIS_WIDTH + x
                    strength = min(activity(mac, point), activity(windows, point + shift))
                    if strength > 0.10:
                        tile.append((strength, point))
            selected.extend((point, point + shift) for _, point in sorted(tile, reverse=True)[:4])
    return selected


def correlation(mac: list[tuple[int, ...]], windows: list[tuple[int, ...]], indices: range, offset: int) -> float:
    dot = square_mac = square_windows = 0
    for index in indices:
        left, right = mac[index + max(0, -offset)], windows[index + max(0, offset)]
        dot += sum(a * b for a, b in zip(left, right))
        square_mac += sum(a * a for a in left)
        square_windows += sum(b * b for b in right)
    return dot / math.sqrt(square_mac * square_windows) if square_mac and square_windows else 0.0


def estimate_alignment(mac: list[bytes], windows: list[bytes], fps: int, frames: int) -> dict:
    """Use a fixed phase trim only when several temporal windows support it."""
    max_shift = round(fps * 0.65)
    mac_limit = min(max_shift, max(0, len(mac) - frames))
    windows_limit = min(max_shift, max(0, len(windows) - frames))
    lag, stride = max(2, round(fps * .12)), max(1, round(fps * .1))
    dx, dy = spatial_registration(mac, windows)
    points = feature_points(mac, windows, dx + dy * ANALYSIS_WIDTH, lag)
    base = {
        "algorithm": "multi-window signed motion correlation",
        "analysisRegistrationPixels": [dx, dy],
        "features": len(points),
        "keiraTrimFrames": 0,
        "wallpaperEngineTrimFrames": 0,
        "applied": False,
    }
    timeline = min(len(mac) - mac_limit, len(windows) - windows_limit, frames) - lag
    if len(points) < 12 or timeline < fps * 2:
        return base | {"reason": "insufficient shared motion"}
    mac_signals = [tuple(mac[t + lag][a] - frame[a] for a, _ in points)
                   for t, frame in enumerate(mac[:-lag])]
    windows_signals = [tuple(windows[t + lag][b] - frame[b] for _, b in points)
                       for t, frame in enumerate(windows[:-lag])]
    windows_of_time = [range(index * timeline // 3, (index + 1) * timeline // 3, stride)
                       for index in range(3)]
    offsets = range(-mac_limit, windows_limit + 1)
    scores = [{offset: correlation(mac_signals, windows_signals, indices, offset) for offset in offsets}
              for indices in windows_of_time]
    penalty = 0.0015
    def consensus(offset: int) -> float:
        return median(score[offset] for score in scores) - penalty * abs(offset)

    candidate = max(offsets, key=consensus)
    peak_offsets = [max(offsets, key=lambda offset: score[offset] - penalty * abs(offset)) for score in scores]
    close_threshold = max(2, round(fps * 0.13))
    support = sum(abs(peak - candidate) <= close_threshold and score[candidate] >= score[0] - 0.01
                  for peak, score in zip(peak_offsets, scores))
    baseline = median(score[0] for score in scores)
    improvement = median(score[candidate] for score in scores) - baseline
    report = base | {
        "candidateWindowsOffsetFrames": candidate,
        "peakWindowsOffsetsFrames": peak_offsets,
        "supportingWindows": support,
        "baselineCorrelation": round(baseline, 4),
        "candidateCorrelation": round(baseline + improvement, 4),
    }
    strong = improvement >= 0.015 and baseline + improvement >= 0.23
    modest = (
        abs(candidate) <= close_threshold + 1
        and improvement >= 0.045
        and baseline + improvement >= 0.16
    )
    if candidate and support >= 2 and (strong or modest):
        return report | {
            "keiraTrimFrames": max(0, -candidate),
            "wallpaperEngineTrimFrames": max(0, candidate),
            "applied": True,
            "confidence": "strong" if strong else "moderate",
            "reason": "consistent measured improvement",
        }
    return report | {"reason": "capture-start alignment; no confident improvement"}


def verify_viewport(clip: Path, mac: dict, windows: dict) -> None:
    for capture in (mac, windows):
        if (capture.get("width"), capture.get("height")) != (WIDTH, HEIGHT):
            raise ValueError(f"both captures must use {WIDTH}×{HEIGHT}")
    process = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=width,height",
         "-of", "json", str(clip)],
        check=True, capture_output=True,
    )
    stream, = json.loads(process.stdout)["streams"]
    if (stream["width"], stream["height"]) != (WIDTH, HEIGHT):
        raise ValueError("Keira native clip resolution does not match capture manifest")


def signature(mac_clip: Path, frames: list[WindowsFrame], mac: dict, windows: dict, args: argparse.Namespace) -> str:
    digest = hashlib.sha256(json.dumps(
        [ALGORITHM, args.fps, args.seconds, mac, windows], sort_keys=True,
    ).encode())
    digest.update(sha256(mac_clip).encode())
    for frame in frames:
        digest.update(f"{frame.time:.9f}:{sha256(frame.path)}".encode())
    return digest.hexdigest()


def completed(destination: Path, input_signature: str) -> bool:
    try:
        manifest = read_json(destination / "manifest.json")
        return manifest.get("status") == "ok" and manifest["inputSHA256"] == input_signature and all(
            sha256(destination / name) == manifest["files"][name]["sha256"] for name in MEDIA
        )
    except (OSError, KeyError, ValueError, AttributeError):
        return False


def encode_pair(mac_clip: Path, windows_sequence: Path, output: Path, fps: int, frames: int, alignment: dict) -> None:
    cut_mac, cut_windows = alignment["keiraTrimFrames"], alignment["wallpaperEngineTrimFrames"]
    common = "setpts=PTS-STARTPTS,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p"
    filter_graph = (
        f"[0:v]fps={fps},trim=start_frame={cut_mac},{common}[k];"
        f"[1:v]{common}[w];[k][w]hstack=inputs=2:shortest=1[v]"
    )
    target = output / "paired.mp4"
    ffmpeg(
        "-i", mac_clip, "-framerate", fps, "-start_number", cut_windows, "-i", windows_sequence,
        "-filter_complex_threads", 2, "-filter_complex", filter_graph, "-map", "[v]", "-frames:v", frames,
        "-an", "-c:v", "libx264", "-preset", "fast", "-threads", 5, "-crf", 20, "-pix_fmt", "yuv420p",
        "-color_range", "tv", "-color_primaries", "bt709", "-color_trc", "bt709", "-colorspace", "bt709",
        "-movflags", "+faststart", target,
    )
    probe = subprocess.run(
        ["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
         "stream=width,height,nb_frames,avg_frame_rate", "-of", "json", str(target)],
        check=True, capture_output=True,
    )
    video, = json.loads(probe.stdout)["streams"]
    if (video["width"], video["height"], int(video["nb_frames"]), video["avg_frame_rate"]) != (
        WIDTH * 2, HEIGHT, frames, f"{fps}/1"
    ):
        raise ValueError("packed video does not have the expected viewport, cadence, and frame count")
    for x, filename in ((0, "keira.webp"), (WIDTH, "wallpaper-engine.webp")):
        png = output / "poster.png"
        ffmpeg("-i", target, "-vf", f"crop={WIDTH}:{HEIGHT}:{x}:0", "-frames:v", 1, png)
        subprocess.run(
            ["cwebp", "-quiet", "-lossless", "-m", "5", str(png), "-o", str(output / filename)],
            check=True,
        )
        png.unlink()


def pack(args: argparse.Namespace, workshop_id: str) -> dict:
    mac_dir, windows_dir = args.mac / workshop_id, args.windows / workshop_id
    clip = mac_dir / "keira.mkv"
    mac = read_json(mac_dir / "manifest.json")
    windows = windows_manifest(args.windows, workshop_id)
    hashes = match_sources(mac, windows)
    verify_viewport(clip, mac, windows)
    frames = windows_frames(windows_dir)
    input_signature = signature(clip, frames, mac, windows, args)
    destination = args.output / workshop_id
    if args.resume and completed(destination, input_signature):
        print(f"{workshop_id}: reused verified comparison", flush=True)
        return {"id": workshop_id, "status": "reused"}
    with TemporaryDirectory(prefix=f".{workshop_id}-", dir=args.output) as scratch:
        stage = Path(scratch)
        normalized = stage / "normalized"
        windows_count = normalize_windows(frames, normalized, args.fps)
        sequence = normalized / "%05d.jpg"
        left = analysis_frames(args.fps, "-i", clip)
        right = analysis_frames(args.fps, "-framerate", args.fps, "-i", sequence)
        requested_frames = round(args.fps * args.seconds)
        frame_count = min(requested_frames, len(left), len(right))
        if frame_count < requested_frames - max(2, args.fps // 10):
            raise ValueError("capture is too short. Record at least one second past the requested comparison duration.")
        alignment = estimate_alignment(left, right, args.fps, frame_count)
        encode_pair(clip, sequence, stage, args.fps, frame_count, alignment)
        manifest = {
            "id": workshop_id,
            "status": "ok",
            "algorithmVersion": ALGORITHM,
            "inputSHA256": input_signature,
            **hashes,
            "keiraRuntimeSHA256": mac.get("runtimeSHA256"),
            "wallpaperEngineVersion": windows.get("productVersion"),
            "wallpaperEngineRuntimeSHA256": windows.get("rendererHash"),
            "width": WIDTH,
            "height": HEIGHT,
            "fps": args.fps,
            "frameCount": frame_count,
            "alignment": alignment,
            "sourceFrameCounts": {"keira": len(left), "wallpaperEngine": len(frames), "windowsTimeline": windows_count},
            "files": {name: {"bytes": (stage / name).stat().st_size, "sha256": sha256(stage / name)}
                      for name in MEDIA},
        }
        (stage / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        destination.mkdir(exist_ok=True)
        for name in (*MEDIA, "manifest.json"):
            os.replace(stage / name, destination / name)
    print(f"{workshop_id}: {frame_count} frames, {alignment['reason']}", flush=True)
    return {"id": workshop_id, "status": "ok"}


def pack_safely(args: argparse.Namespace, workshop_id: str) -> dict:
    try:
        return pack(args, workshop_id)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, subprocess.SubprocessError) as error:
        print(f"{workshop_id}: {error}", file=sys.stderr, flush=True)
        failure = {"id": workshop_id, "status": "failed", "error": str(error)}
        destination = args.output / workshop_id
        destination.mkdir(exist_ok=True)
        with TemporaryDirectory(prefix=".failure-", dir=destination) as scratch:
            report = Path(scratch) / "manifest.json"
            report.write_text(json.dumps(failure, indent=2) + "\n")
            os.replace(report, destination / report.name)
        return failure


def main() -> int:
    args = arguments()
    for command in ("ffmpeg", "ffprobe", "cwebp"):
        if not shutil.which(command):
            raise SystemExit(f"missing required command: {command}")
    args.output.mkdir(parents=True, exist_ok=True)
    ids = list(dict.fromkeys(args.ids))
    if args.jobs == 1 or len(ids) == 1:
        results = [pack_safely(args, workshop_id) for workshop_id in ids]
    else:
        with ProcessPoolExecutor(max_workers=min(args.jobs, len(ids))) as pool:
            results = list(pool.map(pack_safely, [args] * len(ids), ids))
    (args.output / "manifest.json").write_text(json.dumps(results, indent=2) + "\n")
    return int(any(row["status"] == "failed" for row in results))


if __name__ == "__main__":
    sys.exit(main())
