import io
import json
from pathlib import Path
import re
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import capture_comparison_windows as capture


class CaptureModeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.output = Path(temporary.name)
        self.command = ["capture", "--host", "offline", "--output", temporary.name]
        denied = patch.object(capture.subprocess, "run", side_effect=AssertionError("unexpected external command"))
        denied.start()
        self.addCleanup(denied.stop)

    def requests(self, *arguments):
        calls = []

        def batch(host, output, projects, fps, seconds, *, stock=False):
            calls.append((projects, fps, seconds, stock))
            return {"projects": [{"id": project, "status": "complete"} for project in projects]}

        with patch.object(sys, "argv", self.command + list(arguments)), \
             patch.object(capture, "capture_batch", batch), patch.object(capture, "verified_capture", return_value=True):
            self.assertFalse(capture.main())
        report = json.loads((self.output / "summary.json").read_text())
        self.assertEqual([p["id"] for p in report["projects"]], [name for ids, *_ in calls for name in ids])
        return calls

    def test_stock_batches_and_helper_allowlist_agree(self):
        helper = capture.SCRIPT.read_text().split("$stockProjects = @(", 1)[1].split(")", 1)[0]
        self.assertEqual(tuple(re.findall(r"'([a-z_]+)'", helper)), capture.STOCK_PROJECTS)
        calls = self.requests("--stock")
        self.assertEqual([len(ids) for ids, *_ in calls], [4, 4, 4, 2])
        self.assertEqual(tuple(name for ids, *_ in calls for name in ids), capture.STOCK_PROJECTS)
        self.assertTrue(all(call[1:] == (30, 3, True) for call in calls))

    def test_selection_and_workshop_defaults(self):
        self.assertEqual(self.requests("--stock", "--seconds", "4", "ricepod", "dino_run", "ricepod"),
                         [(["ricepod", "dino_run"], 30, 4, True)])
        self.assertEqual(self.requests("123456", "789"), [(["123456", "789"], 30, 10, False)])

    def test_reject_invalid_selections_before_contacting_host(self):
        for args in [[], ["ricepod"], ["001"], ["123456", "ricepod"], ["--stock", "123456"],
                     ["--stock", "../ricepod"], ["--stock", "dino_run", "unknown"]]:
            with self.subTest(args=args), patch.object(sys, "argv", self.command + args), \
                 patch.object(sys, "stderr", io.StringIO()), self.assertRaises(SystemExit) as error:
                capture.main()
            self.assertEqual(error.exception.code, 2)


if __name__ == "__main__":
    unittest.main()
