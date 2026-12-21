#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Measure matched, unaltered 720p RGB frames from private Scene captures."""

import argparse
import json
from pathlib import Path
import re
from statistics import mean

import numpy as np
from PIL import Image

from export_scene_sequence import local_path, regular_input


def frames(directory: Path) -> dict[int, Path]:
    paths = {}
    for path in local_path(directory).iterdir():
        if match := re.fullmatch(r"frame-([0-9]{4})\.png", path.name):
            paths[int(match[1])] = path
            if len(paths) > 360:
                raise ValueError("expected at most 360 frames")
    if not paths:
        raise ValueError(f"no frame-NNNN.png samples in {directory}")
    return paths


def read(path: Path) -> np.ndarray:
    with regular_input(path, 16 * 1024 * 1024) as (handle, _), Image.open(handle, formats=["PNG"]) as image:
        if image.size != (1280, 720) or image.mode != "RGB" or image.is_animated:
            raise ValueError(f"expected a single RGB 1280 × 720 PNG at {path}")
        return np.asarray(image, dtype=np.float32)


def luma_blocks(image: np.ndarray) -> np.ndarray:
    luma = image[:, :, 0] * 0.2126 + image[:, :, 1] * 0.7152 + image[:, :, 2] * 0.0722
    height, width = luma.shape
    return luma.reshape(height // 8, 8, width // 8, 8).transpose(0, 2, 1, 3).reshape(-1, 64)


def metrics(sample: np.ndarray, reference: np.ndarray) -> dict:
    diff = np.abs(sample - reference)
    x, y = luma_blocks(sample), luma_blocks(reference)
    mx, my = x.mean(axis=1), y.mean(axis=1)
    x -= mx[:, None]
    y -= my[:, None]
    # SSIM with disjoint 8x8 windows, population moments and 8-bit range.
    c1, c2 = (0.01 * 255) ** 2, (0.03 * 255) ** 2
    brightness = (2 * mx * my + c1) / (mx * mx + my * my + c1)
    contrast = (2 * (x * y).mean(axis=1) + c2) / ((x * x + y * y).mean(axis=1) + c2)
    return dict(mae=float(diff.mean()), ssim=float((brightness * contrast).mean()),
                within10=float((diff.max(axis=2) <= 10).mean()), exact=bool(diff.max() == 0))


def score(reference: Path, candidate: Path, offset: int) -> dict:
    expected, actual = frames(reference), frames(candidate)
    if {i + offset for i in expected} != actual.keys():
        raise ValueError("frame numbers disagree after the specified offset")
    rows = [dict(reference=i, candidate=i + offset,
                 **metrics(read(actual[i + offset]), read(expected[i]))) for i in sorted(expected)]
    return dict(frames=rows, exact=sum(r["exact"] for r in rows),
                **{k: mean(r[k] for r in rows) for k in ("mae", "ssim", "within10")})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference", type=Path, required=True)
    parser.add_argument("--candidate", type=Path, required=True)
    parser.add_argument("--offset", type=int, default=0, help="candidate index minus reference index")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    try:
        result = score(args.reference, args.candidate, args.offset)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    if args.json:
        print(json.dumps(result))
    else:
        fill = round(result["within10"] * 30)
        print(f"[{'#' * fill}{'.' * (30 - fill)}] {result['within10']:.1%} of pixels within 10/255 per channel")
        print(f"RGB MAE {result['mae']:.2f}/255   Luma SSIM {result['ssim']:.4f}   "
              f"Exact frames {result['exact']}/{len(result['frames'])}")
