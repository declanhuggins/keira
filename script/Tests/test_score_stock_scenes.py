#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Synthetic stock capture tests without installed wallpapers or a GPU."""

import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
try:
    import score_stock_scenes as stock
except ModuleNotFoundError as error:
    if error.name not in ("PIL", "numpy"):
        raise
    raise unittest.SkipTest("The optional image scorer needs NumPy and Pillow") from error


class StockScoreTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.windows = self.root / "windows"
        self.scenes = self.root / "scenes"
        self.capture = self.windows / "retro"
        self.scene = self.scenes / "retro"
        self.assets = self.root / "assets"
        for folder in (self.capture, self.scene, self.assets):
            folder.mkdir(parents=True)
        project = b'{"type":"scene","file":"scene.json"}'
        (self.scene / "project.json").write_bytes(project)
        (self.scene / "scene.json").write_bytes(b"{}")
        self.meta = dict(id="retro", width=1280, height=720, fps=30, packageFile="scene.json",
                         projectHash=hashlib.sha256(project).hexdigest(),
                         packageHash=hashlib.sha256(b"{}").hexdigest(), frames=3, readyDelaySeconds=0.05)
        self.manifest = self.capture / "manifest.json"
        self.manifest.write_text(json.dumps(self.meta), encoding="utf-8-sig")
        self.timing = self.capture / "timing.csv"
        self.timing.write_text("file,time\nframe-0001.jpg,0.001\nframe-0002.jpg,0.008\nframe-0003.jpg,0.083\n")

    def load(self):
        return stock.inputs(self.windows, self.scenes, "retro")

    def test_cli_scores_every_sample_including_repeated_slots(self):
        img = stock.Image.new("RGB", stock.SIZE, (255, 0, 0))
        for i in (1, 2, 3):
            img.save(self.capture / f"frame-{i:04d}.jpg")
        red, green, blue = stock.reference(self.capture / "frame-0001.jpg")[0, 0]
        # At the threshold all three channels pass. A single difference of 11 fails.
        raw = b"".join(bytes([blue, green, red - delta, 255]) * (1280 * 720) for delta in (10, 11))
        output = self.root / "result"
        with patch.object(stock, "build_driver"), patch.object(stock.subprocess, "Popen") as popen:
            proc = popen.return_value.__enter__.return_value
            proc.stdout = io.BytesIO(raw)
            proc.wait.return_value = 0
            stock.main(["--windows", str(self.windows), "--scenes", str(self.scenes),
                        "--assets", str(self.assets), "--output", str(output), "retro"])
            self.assertEqual(popen.call_args.args[0][-1], "2,4")
        result = json.loads((output / "retro/result.json").read_text())
        self.assertEqual(result["frames"], 3)
        self.assertEqual([row[2] for row in result["rows"]], [2, 2, 4])
        self.assertAlmostEqual(result["mae"], 31 / 9)
        self.assertAlmostEqual(result["within"], 2 / 3)
        self.assertEqual(result["rows"][1][-2:], [0, 0])
        self.assertAlmostEqual(result["rows"][2][-1], 1 / 3)

    def test_hashes_and_unexpected_package(self):
        for file in ("project.json", "scene.json"):
            path = self.scene / file
            original = path.read_bytes()
            path.write_bytes(original + b" ")
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                self.load()
            path.write_bytes(original)
        (self.scene / "scene.pkg").write_bytes(b"x")
        with self.assertRaisesRegex(ValueError, "overriding"):
            self.load()

    def test_invalid_manifest_and_timestamps(self):
        for field, value in [("frames", 2), ("fps", 60), ("readyDelaySeconds", -1),
                             ("readyDelaySeconds", 11.98), ("packageFile", "../scene.json")]:
            self.manifest.write_text(json.dumps({**self.meta, field: value}))
            with self.assertRaises(ValueError):
                self.load()
        self.manifest.write_text(json.dumps(self.meta))
        valid = self.timing.read_text()
        for value in ("nan", "inf", "-1", "0.083", "0.000"):
            self.timing.write_text(valid.replace("0.008", value))
            with self.assertRaises(ValueError):
                self.load()
        self.timing.write_text(valid.replace("frame-0002", "../frame-0002"))
        with self.assertRaises(ValueError):
            self.load()

    def test_reject_links_bad_images_and_incomplete_output(self):
        path = self.capture / "frame-0001.jpg"
        stock.Image.new("RGB", (16, 16)).save(path)
        with self.assertRaises(ValueError):
            stock.reference(path)
        with self.assertRaises(RuntimeError):
            stock.measure(io.BytesIO(b"x"), self.load()[2])
        (self.capture / "frame-0002.jpg").symlink_to(path)
        with self.assertRaises(ValueError):
            self.load()


if __name__ == "__main__":
    unittest.main()
