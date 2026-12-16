# SPDX-License-Identifier: MIT
"""Regression tests for digest comparisons. No process or GPU required."""
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import compare_renderer_frames as frames


class RecordedReferenceTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.report = Path(directory.name) / "report.json"
        self.image = b"\x00\xff\x00\xff" * (frames.WIDTH * frames.HEIGHT)
        self.data = {
            "width": frames.WIDTH, "height": frames.HEIGHT,
            "binarySHA256": ["a" * 64, "b" * 64],
            "results": [
                dict(case=case, frames=count, sha256=[hashlib.sha256(self.image * count).hexdigest(), "c" * 64])
                for case in frames.CASES for count in [2 if case == "animated" else 1]
            ]
        }

    def read(self):
        self.report.write_text(json.dumps(self.data))
        return frames.recorded_reference(self.report)

    def test_only_captures_candidate_and_uses_first_hash(self):
        reference, recorded = self.read()
        self.assertEqual(reference, "a" * 64)
        with patch.object(frames, "capture", return_value=self.image * 2) as capture:
            result = frames.compare("animated", ["candidate"], recorded)
            capture.assert_called_once_with("animated", "candidate")
        self.assertTrue(result["matchesReference"])
        self.assertEqual(result["differentPixels"], 0)
        self.assertEqual(result["frames"], 2)

    def test_mismatch_does_not_invent_a_pixel_count(self):
        _, recorded = self.read()
        with patch.object(frames, "capture", return_value=bytes(len(self.image))):
            result = frames.compare("solid", ["candidate"], recorded)
        self.assertFalse(result["matchesReference"])
        self.assertIsNone(result["differentPixels"])

    def test_rejects_missing_wrong_size_and_incomplete_animation(self):
        self.data["height"] -= 1
        with self.assertRaises(ValueError):
            self.read()
        self.data["height"] += 1
        self.data["results"][-1]["frames"] = 1
        with self.assertRaises(ValueError):
            self.read()
        self.data["results"].pop()
        with self.assertRaises(ValueError):
            self.read()

    def test_rejects_bad_digest(self):
        self.data["results"][0]["sha256"][0] = "x" * 64
        with self.assertRaises(ValueError):
            self.read()


if __name__ == "__main__":
    unittest.main()
