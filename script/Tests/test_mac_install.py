# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

from script.Tests.smoke_mac_install import make_fixture, verify_info, ROOT


class MacInstallTests(unittest.TestCase):
    def setUp(self):
        self.info = plistlib.loads((ROOT / "script/lib/Keira-Info.plist").read_bytes())
        # Model the Release configuration of build_and_run.sh. The install test
        # reads the actual signed Info.plist without removing or overriding keys.
        del self.info["NSBonjourServices"], self.info["NSLocalNetworkUsageDescription"]
        self.info.update(CFBundleShortVersionString="1.0.0", CFBundleVersion="10010")

    def test_distribution_identity(self):
        verify_info(self.info, "1.0.0", "10010")
        for key, value in [("CFBundleVersion", "2"), ("LSMinimumSystemVersion", "27.0"),
                           ("NSBonjourServices", []), ("SUFeedURL", "https://example.com")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify_info({**self.info, key: value}, "1.0.0", "10010")
        self.info["CFBundleDocumentTypes"][0]["LSItemContentTypes"].append("public.zip-archive")
        with self.assertRaises(ValueError):
            verify_info(self.info, "1.0.0", "10010")

    def test_shared_file(self):
        with tempfile.TemporaryDirectory() as folder:
            fixture = Path(folder) / "Example.keirawallpaper"
            manifest, image = make_fixture(fixture)
            with zipfile.ZipFile(fixture) as archive:
                self.assertEqual(set(archive.namelist()), {"project.json", "art.png"})
                self.assertEqual(json.loads(archive.read("project.json")), manifest)
                self.assertEqual(archive.read(manifest["file"]), image)
