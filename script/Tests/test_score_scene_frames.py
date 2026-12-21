#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Synthetic frame comparisons without access to any wallpaper library."""

from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
try:
    from score_scene_frames import Image, score
except ModuleNotFoundError as error:
    if error.name not in ("PIL", "numpy"):
        raise
    raise unittest.SkipTest("The optional image scorer needs NumPy and Pillow") from error


class FrameScoreTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.ref = self.root / "ref"
        self.actual = self.root / "actual"
        self.ref.mkdir()
        self.actual.mkdir()

    def testKnownOffsetAndChannelTolerance(self):
        reference = Image.new("RGB", (1280, 720), (65, 77, 88))
        reference.save(self.ref / "frame-0010.png")
        reference.save(self.ref / "frame-0012.png")
        reference.save(self.actual / "frame-0014.png")
        candidate = reference.copy()
        candidate.paste((55, 87, 98), (0, 0, 640, 720))
        candidate.paste((65, 77, 99), (640, 0, 1280, 720))
        candidate.save(self.actual / "frame-0016.png")
        result = score(self.ref, self.actual, 4)
        self.assertEqual(result["exact"], 1)
        self.assertEqual(result["within10"], 0.75)
        self.assertAlmostEqual(result["mae"], 41 / 12, places=5)
        self.assertAlmostEqual(result["frames"][0]["ssim"], 1)
        self.assertLess(result["ssim"], 1)
        with self.assertRaises(ValueError):
            score(self.ref, self.actual, 0)
        (self.actual / "frame-0016.png").unlink()
        with self.assertRaises(ValueError):
            score(self.ref, self.actual, 4)

    def testRejectsWrongDimensionsAndLinks(self):
        Image.new("RGB", (16, 16)).save(self.ref / "frame-0001.png")
        path = self.actual / "frame-0001.png"
        Image.new("RGB", (16, 16)).save(path)
        with self.assertRaises(ValueError):
            score(self.ref, self.actual, 0)
        path.unlink()
        path.symlink_to(self.ref / path.name)
        with self.assertRaises(OSError):
            score(self.ref, self.actual, 0)
