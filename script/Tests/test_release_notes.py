# SPDX-License-Identifier: MIT
import unittest
from script.lib.release_notes import check_history, notes


class MacReleaseTests(unittest.TestCase):
    def test_stable_versions_increase_numerically(self):
        check_history("1.10.0", False, {"v1.9.9", "v2.0.0-beta", "misc"}, [])
        for version in ("1.9.9", "1.10.0"):
            with self.assertRaises(ValueError):
                check_history(version, False, {"v1.10.0"}, [])

    def test_rejects_draft_collision(self):
        with self.assertRaisesRegex(ValueError, "draft"):
            check_history("1.0.0", True, set(), [{"tag_name": "v1.0.0", "draft": True}])

    def test_preserves_active_update_feed(self):
        past = [{"tag_name": "v1.0.0", "draft": False, "prerelease": False,
                 "assets": [{"name": "appcast.xml"}]}]
        with self.assertRaisesRegex(ValueError, "feed"):
            check_history("1.1.0", False, set(), past)
        check_history("1.1.0", True, set(), past)

    def test_website_release_contract(self):
        for updates in (True, False):
            body = notes("1.2.3", updates)
            self.assertEqual(body.splitlines().count("<!-- keira-macos-signed-notarized:v1.2.3 -->"), 1)
            self.assertIn("Apple silicon · macOS 26 or later", body)
            self.assertIn("Keira.dmg", body)
            self.assertNotIn("macOS-arm64.zip", body)
            self.assertIn("Keira-1.2.3-source.tar.gz", body)
            self.assertIn("SHA256SUMS", body)
            self.assertIn("https://app.keiraengine.com/support/", body)
            self.assertEqual("supports signed automatic updates" in body, updates)
