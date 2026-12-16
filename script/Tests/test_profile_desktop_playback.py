import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from profile_desktop_playback import MachTimebase, SCHEMA_VERSION, Usage, compare, summarize


def usage(cpu_ms, interrupt, package_idle, footprint_mib, start=123):
    return Usage(start, cpu_ms * 1_000_000, interrupt, package_idle, footprint_mib * 1024**2)


def capture(app, cpu=5):
    metrics = {"cpuPercent": cpu, "interruptWakeupsPerSecond": 4}
    return {
        "schemaVersion": SCHEMA_VERSION,
        "app": app,
        "version": "benchmark-build",
        "platform": {"macOS": "27.3", "kernel": "27.3.0", "architecture": "arm64"},
        "powerSource": "AC Power",
        "workload": {"host": "lab-mac", "wallpaper": "synthetic scene"},
        "settleSeconds": 10,
        "requestedSampleSeconds": 30,
        "fpsMethod": "synthetic drawable presentation count",
        "observedFPS": 30,
        "appTotals": metrics,
        "processes": {"host": metrics, "compositor": {"cpuPercent": 2}},
    }


class DesktopPlaybackProfileTests(unittest.TestCase):
    def test_mach_timebase(self):
        self.assertEqual(MachTimebase(125, 3).nanoseconds(1_791_840), 74_660_000)
        self.assertEqual(MachTimebase(1, 1).nanoseconds(500), 500)
        with self.assertRaises(ValueError):
            MachTimebase(0, 0).nanoseconds(1)

    def test_interval_counters_and_concurrent_footprint(self):
        rows = [
            {"host": usage(100, 20, 8, 14), "scene": usage(500, 100, 15, 40)},
            {"host": usage(150, 22, 9, 22), "scene": usage(550, 101, 20, 29)},
            {"host": usage(160, 24, 10, 19), "scene": usage(620, 106, 22, 40)},
        ]
        summary = summarize(rows, ["host", "scene"], 2)
        self.assertEqual(summary, {
            "cpuPercent": 9,
            "interruptWakeupsPerSecond": 5,
            "packageIdleWakeupsPerSecond": 4.5,
            "medianFootprintMiB": 54,
            "peakFootprintMiB": 59,
        })

    def test_rejects_a_reused_pid_or_reset_counters(self):
        first = {"host": usage(100, 20, 8, 14)}
        with self.assertRaisesRegex(ValueError, "replaced"):
            summarize([first, {"host": usage(200, 20, 8, 14, start=124)}], ["host"], 2)
        with self.assertRaisesRegex(ValueError, "backward"):
            summarize([first, {"host": usage(100, 19, 8, 14)}], ["host"], 2)

    def test_summarizes_trials_without_combining_compositor_and_app(self):
        summary = compare([capture("keira", 10), capture("wallpapermachine"), capture("keira", 30)])
        keira = summary["apps"]["keira"]
        self.assertEqual(keira["trials"], 2)
        self.assertEqual(keira["appMedian"]["cpuPercent"], 20)
        self.assertEqual(keira["compositorMedian"]["cpuPercent"], 2)
        self.assertEqual(keira["observedFPSMedian"], 30)
        self.assertEqual(keira["sampledAppProcesses"], ["host"])

    def test_rejects_different_power_workload_scope_and_fps_method(self):
        keira = capture("keira")
        machine = capture("wallpapermachine")
        for field, value in {
            "powerSource": "Battery Power",
            "workload": {"host": "different-mac"},
            "fpsMethod": None,
        }.items():
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, field):
                compare([keira, {**machine, field: value}])
        del machine["processes"]["compositor"]
        with self.assertRaisesRegex(ValueError, "compositor"):
            compare([keira, machine])

    def test_rejects_mixing_versions_or_process_roles_within_one_app(self):
        keira = capture("keira")
        machine = capture("wallpapermachine")
        with self.assertRaisesRegex(ValueError, "one keira build"):
            compare([keira, {**keira, "version": "other-version"}, machine])
        extra_helper = copy.deepcopy(keira)
        extra_helper["processes"]["scene"] = {"cpuPercent": 4}
        with self.assertRaisesRegex(ValueError, "process roles"):
            compare([keira, extra_helper, machine])


if __name__ == "__main__":
    unittest.main()
