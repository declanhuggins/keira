# SPDX-License-Identifier: MIT
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

from script.Tests.smoke_private_mac import make_fixture, verify_info, ROOT


class PrivateMacTests(unittest.TestCase):
    def setUp(self):
        self.info = plistlib.loads((ROOT / "script/Keira-Info.plist").read_bytes())
        # Model the Release configuration of build_and_run.sh. The hosted test
        # reads the actual signed Info.plist without removing or overriding keys.
        del self.info["NSBonjourServices"], self.info["NSLocalNetworkUsageDescription"]
        self.info.update(CFBundleShortVersionString="0.0.2", CFBundleVersion="3")

    def test_distribution_identity(self):
        verify_info(self.info)
        for key, value in [("CFBundleVersion", "2"), ("LSMinimumSystemVersion", "27.0"),
                           ("NSBonjourServices", []), ("SUFeedURL", "https://example.com")]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify_info({**self.info, key: value})
        self.info["CFBundleDocumentTypes"][0]["LSItemContentTypes"].append("public.zip-archive")
        with self.assertRaises(ValueError):
            verify_info(self.info)

    def test_shared_file(self):
        with tempfile.TemporaryDirectory() as folder:
            fixture = Path(folder) / "Hope.keirawallpaper"
            manifest, image = make_fixture(fixture)
            with zipfile.ZipFile(fixture) as archive:
                self.assertEqual(set(archive.namelist()), {"project.json", "art.png"})
                self.assertEqual(json.loads(archive.read("project.json")), manifest)
                self.assertEqual(archive.read(manifest["file"]), image)

    def test_manual_read_only_rehearsal(self):
        workflow = (ROOT / ".github/workflows/private-rehearsal.yml").read_text()
        self.assertIn("on:\n  workflow_dispatch:", workflow)
        self.assertIn("contents: read", workflow)
        for unexpected in (": write", "gh release ", "git push ", "release.yml", "appcast.xml"):
            self.assertNotIn(unexpected, workflow)
        self.assertIn("KEIRA_WITH_SPARKLE: '0'", workflow)
        self.assertIn("test \"$GITHUB_SHA\" = \"$REVIEWED\"", workflow)
        self.assertIn("test \"$GITHUB_REF\" = refs/heads/main", workflow)
        self.assertIn(".draft == true and .target_commitish == $sha", workflow)
