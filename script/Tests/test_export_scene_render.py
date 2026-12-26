#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Isolated Scene export tests. Integration uses only the locally built MIT debug app."""

import contextlib
import io
import json
from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "script"))
sys.path.insert(0, str(ROOT / "script/Tests"))
import export_scene_render as exporter
from check_render_provider import package, png


CANDIDATE = ROOT / ".build/keira-renderer/Debug/output/KeiraSceneRenderer.app"


class ExportTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="keira-export-test-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.project = self.root / "fixture"
        self.project.mkdir()
        (self.project / "project.json").write_text('{"type":"scene","file":"scene.json"}')
        scene = {"general": {"orthogonalprojection": {"width": 640, "height": 360}},
                 "objects": [{"image": "white.png", "size": "640 360",
                              "color": {"user": "tint", "value": "1 0 0"}}]}
        (self.project / "scene.pkg").write_bytes(package({
            "scene.json": json.dumps(scene).encode(), "white.png": png()
        }))

    def arguments(self, *flags, directory="render"):
        argv = ["export_scene_render.py", "--project", str(self.project),
                "--output", str(self.root / directory), *flags]
        with patch.object(sys, "argv", argv):
            return exporter.parse_arguments()

    def test_compatibility_defaults_are_unchanged(self):
        args = self.arguments()
        self.assertFalse(args.candidate)
        self.assertEqual(args.runtime, exporter.DEFAULT_RUNTIME)
        self.assertEqual(args.assets, exporter.DEFAULT_ASSETS)
        self.assertEqual(args.offsets, [0.75, 2.5, 5.0])

    def test_candidate_rejects_unsupported_options_before_launch(self):
        options = [
            ["--object", "lamp"], ["--diagnostic-frame", "0"], ["--frame-stages"],
            ["--frame-after-object", "0"], ["--parallax", "0", "1"],
            ["--audio-level", "0"], ["--keep-session"], ["--width", "0"],
            ["--width", "8192", "--height", "8192"], ["--offsets", "nan"], ["--max-pixels", "-1"],
        ]
        for flags in options:
            with self.subTest(flags=flags), contextlib.redirect_stderr(io.StringIO()):
                with self.assertRaises(SystemExit) as failure:
                    self.arguments("--candidate", *flags)
                self.assertEqual(failure.exception.code, 2)
        self.assertFalse((self.root / "render").exists())

    def test_current_and_legacy_helper_filenames(self):
        for index, name in enumerate(("KeiraSceneRenderer", "KEIRASceneRenderer")):
            host = self.root / f"host-{index}" / "Keira.app"
            binary = host / "Contents/Helpers" / (name + ".app") / "Contents/MacOS" / name
            binary.parent.mkdir(parents=True)
            binary.touch(mode=0o755)
            self.assertTrue(exporter.resolve_runtime(host).samefile(binary))

    def test_candidate_defaults_and_environment(self):
        args = self.arguments("--candidate", "--property", "caption=a=b")
        self.assertIn(args.runtime, exporter.CANDIDATE_RUNTIMES)
        self.assertIsNone(args.assets)
        with patch.dict("os.environ", {"KEIRA_NATIVE_WALLPAPER_SESSION_PATH": "forbidden",
                                       "SCENE_JS_RUNTIME": "1", "SCENE_USER_PROPERTY_unrelated": "true"}):
            environment = exporter.preview_environment(args, self.project / "project.json",
                                                        self.root / "status.json", "token")
        self.assertEqual(environment["SCENE_USER_PROPERTY_caption"], "a=b")
        self.assertEqual(environment["KEIRA_SCENE_RENDITION_PIXEL_WIDTH"], "1920")
        self.assertEqual(environment["KEIRA_SCENE_RENDITION_PIXEL_HEIGHT"], "1080")
        self.assertEqual(environment["KEIRA_SCENE_PREVIEW_SURFACE"], "1")
        self.assertNotIn("SCENE_JS_RUNTIME", environment)
        self.assertNotIn("SCENE_USER_PROPERTY_unrelated", environment)
        self.assertEqual({key: value for key, value in environment.items() if "NATIVE_WALLPAPER" in key},
                         {"KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS": "1"})

    @unittest.skipUnless(sys.platform == "darwin" and CANDIDATE.is_dir(), "requires the MIT debug app on macOS")
    def test_candidate_captures_offscreen_and_exits(self):
        def capture(directory, *flags):
            args = self.arguments("--candidate", "--runtime", str(CANDIDATE),
                                  "--width", "640", "--height", "360",
                                  "--offsets", "0.05", "0", "0", *flags, directory=directory)
            with patch.object(exporter, "SESSION_ROOT", self.root / "no-session"), \
                    patch.object(exporter, "wallpaper_agent_pids", return_value=[]), \
                    patch.object(exporter, "stop_owned_child", side_effect=AssertionError("forced shutdown")):
                summary = exporter.run(args)
            self.assertEqual(summary["status"], "captured", summary)
            self.assertEqual(summary["providerExitStatus"], 0)
            self.assertEqual(summary["providerStatus"]["pid"], summary["providerPID"])
            self.assertGreater(summary["providerStatus"]["previewSurfaceID"], 0)
            self.assertEqual(summary["captureMode"], "offscreen-preview")
            self.assertNotIn("nativeSession", summary)
            self.assertFalse((self.root / "no-session").exists())
            self.assertEqual(json.loads((args.output / "summary.json").read_text()), summary)
            frames = summary["captures"]
            self.assertEqual([frame["offsetSeconds"] for frame in frames], [0, 0.05])
            for frame in frames:
                path = Path(frame["path"])
                self.assertEqual(path.read_bytes()[16:24], struct.pack(">II", 640, 360))
                self.assertEqual(exporter.sha256(path), frame["sha256"])
            return frames[0]["sha256"]

        self.assertNotEqual(capture("red"), capture("green", "--property", "tint=0 1 0"))

    @unittest.skipUnless(sys.platform == "darwin" and CANDIDATE.is_dir(), "requires the MIT debug app on macOS")
    def test_failed_candidate_preserves_diagnostic_without_capture(self):
        (self.project / "scene.pkg").write_bytes(package({"scene.json": b'{"objects":[]}'}))
        args = self.arguments("--candidate", "--runtime", str(CANDIDATE), "--offsets", "0")
        with patch.object(exporter, "wallpaper_agent_pids", return_value=[]), \
                patch.object(exporter, "SESSION_ROOT", self.root / "no-session"):
            summary = exporter.run(args)
        self.assertEqual(summary["status"], "failed", summary)
        self.assertEqual(summary["providerStatus"]["status"], "error")
        self.assertEqual(summary["providerStatus"]["message"], summary["error"])
        self.assertNotEqual(summary["providerExitStatus"], 0)
        self.assertEqual(summary["captures"], [])
        self.assertFalse((self.root / "no-session").exists())


if __name__ == "__main__":
    unittest.main()
