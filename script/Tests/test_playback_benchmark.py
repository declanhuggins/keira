from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import playback_benchmark as suite


class PlaybackBenchmarkTests(unittest.TestCase):
    def test_prepare_resume_and_mismatch(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / "package"
            source.write_bytes(b"test")
            args = SimpleNamespace(path=Path(root), workload="effects", machine="test",
                                   display="display", assets="test", source=source)
            with patch("builtins.print"):
                suite.prepare(args)
                suite.prepare(args)
                source.write_bytes(b"different")
                with self.assertRaises(ValueError):
                    suite.prepare(args)
            self.assertEqual(suite.report(Path(root))["effects-visible"]["remaining"], 6)

    def test_balanced_matrix_and_incomplete_processes(self):
        self.assertEqual(len(list(suite.cases())) * len(suite.ORDER), 96)
        self.assertEqual(suite.ORDER.count("keira"), 3)
        with tempfile.TemporaryDirectory() as root:
            folder = Path(root) / "effects-visible"
            folder.mkdir()
            (folder / "workload.json").write_text("{}")
            args = SimpleNamespace(path=Path(root), case="effects-visible", process=[("host", 1)], app="keira")
            with self.assertRaisesRegex(ValueError, "provider"):
                suite.record(args)


    def test_hour_job_stops_on_pid_reuse_and_keeps_first_block(self):
        with tempfile.TemporaryDirectory() as root:
            source = Path(root) / "media"
            source.write_bytes(b"offline")
            args = SimpleNamespace(path=Path(root), workload="effects", machine="test",
                                   display="display", assets="test", source=source, app="keira",
                                   case="effects-visible", process=[("host", 1), ("scene", 2)])
            old = SimpleNamespace(start_abstime=4)
            new = SimpleNamespace(start_abstime=5)
            with patch("builtins.print"), patch.object(suite.profile, "MacProcessSampler") as meter, \
                 patch.object(suite.profile, "sample", return_value={"version": "test"}) as sample:
                suite.prepare(args)
                meter.return_value.read.side_effect = [old] * 6 + [new, old]
                with self.assertRaisesRegex(ValueError, "replaced"):
                    suite.soak(args)
                self.assertEqual(sample.call_count, 1)
                self.assertEqual(len(list(Path(root).glob("effects-visible/soak-*/1.json"))), 1)
