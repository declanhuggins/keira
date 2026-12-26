#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Use generated local scenes only, including the optional Metal replay."""

import contextlib
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "script"))
sys.path.insert(0, str(ROOT / "script/Tests"))
from check_render_provider import package, png
import export_scene_sequence as sequence


class SequenceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="keira-clock-")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.project = self.root / "fixture"
        self.assets = self.root / "assets"
        self.project.mkdir()
        self.assets.mkdir()
        (self.project / "project.json").write_text('{"type":"scene","file":"scene.json"}')
        motion = {
            "options": {"fps": 30, "length": 30, "mode": "loop"},
            "c0": [{"frame": 0, "value": 50}, {"frame": 30, "value": 590}],
            "c1": [{"frame": 0, "value": 260}],
            "c2": [{"frame": 0, "value": 0}],
        }
        scene = {
            "general": {"orthogonalprojection": {"width": 640, "height": 360}},
            "objects": [{"id": 1, "image": "white.png", "size": "50 50", "color": "1 0 0",
                         "origin": {"value": "50 260 0", "animation": motion}}],
        }
        (self.project / "scene.pkg").write_bytes(package({
            "scene.json": json.dumps(scene).encode(), "white.png": png(),
        }))

    def args(self, *options, output="render"):
        return sequence.parse_args(["--project", str(self.project), "--assets", str(self.assets),
                                    "--output", str(self.root / output), *options])

    def test_bounds_and_indices(self):
        self.assertIsNone(self.args().frames)
        self.assertEqual(self.args("--frames", "359", "2", "2", "0").frames, [0, 2, 359])
        for frame in ("-1", "360", "0.5"):
            with self.subTest(frame=frame), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit):
                    self.args("--frames", frame)

    def test_no_overwrite_or_writes_into_sources(self):
        (self.root / "render").mkdir()
        with self.assertRaises(FileExistsError):
            sequence.export(self.args())
        for output in ("fixture/results", "assets/results"):
            with self.assertRaises(ValueError):
                sequence.export(self.args(output=output))
            self.assertFalse((self.root / output).exists())

    def test_rejects_non_scene_and_linked_input_before_build(self):
        manifest = self.project / "project.json"
        for text in ('{"type":"application"}', '{"type":"scene","file":"../other.json"}'):
            manifest.write_text(text)
            with self.assertRaises(ValueError):
                sequence.export(self.args())
        manifest.write_text('{"type":"scene"}')
        original = (self.project / "scene.pkg").rename(self.root / "other.pkg")
        (self.project / "scene.pkg").symlink_to(original)
        with self.assertRaises(ValueError):
            sequence.export(self.args())
        self.assertFalse((self.root / "render").exists())

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("ffmpeg") and shutil.which("ffprobe")
                         and (sequence.DEFAULT_BUILD / "swift/out/Products/Release/SceneDrawing.o").is_file(),
                         "requires the MIT Release build, macOS Metal and FFmpeg")
    def test_sparse_samples_match_decoded_video_at_exact_indices(self):
        # Exercise both encodings without rendering a twelve-second fixture.
        with patch.object(sequence, "FRAME_COUNT", 4):
            sequence.export(self.args())
            sequence.export(self.args("--frames", "3", "0", output="samples"))
        samples = self.root / "samples"
        metadata = json.loads((samples / "manifest.json").read_bytes())
        self.assertEqual(metadata["frames"], [0, 3])
        self.assertEqual(metadata["sources"]["packageSHA256"],
                         hashlib.sha256((self.project / "scene.pkg").read_bytes()).hexdigest())
        self.assertEqual(sorted(f.name for f in samples.glob("*.png")), ["frame-0000.png", "frame-0003.png"])

        def decode(path):
            return subprocess.check_output(["ffmpeg", "-nostdin", "-v", "error", "-i", path,
                                            "-pix_fmt", "rgb24", "-f", "rawvideo", "pipe:1"])

        movie = decode(self.root / "render/keira.mkv")
        count = 1280 * 720 * 3
        self.assertEqual(len(movie), 4 * count)
        self.assertNotEqual(movie[:count], movie[-count:])
        self.assertTrue(movie[:count] == decode(samples / "frame-0000.png"))
        self.assertTrue(movie[-count:] == decode(samples / "frame-0003.png"))


if __name__ == "__main__":
    unittest.main()
