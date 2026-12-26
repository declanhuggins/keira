import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from compare_workshop_scenes import PACKED_ASSETS, stage, validate_website


class ComparisonStageTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        self.website = root / "site"
        self.website.mkdir()
        for filename in ("package.json", "package-lock.json", "next.config.ts", "postcss.config.mjs", "tsconfig.json"):
            (self.website / filename).write_text("{}")
        next_bin = self.website / "node_modules/next/dist/bin/next"
        next_bin.parent.mkdir(parents=True)
        next_bin.touch()
        self.preview = root / "preview"
        self.packed = root / "packed"
        self.rows = [
            dict(id="7654321", title="First", alt="Sea", author="Artist",
                 artworkName="Photographer", artworkURL="https://example.org/photo"),
            dict(id="1234567", title="Second", alt="Sky", author="Creator"),
        ]
        for row in self.rows:
            path = self.packed / row["id"]
            path.mkdir(parents=True)
            manifest = dict(id=row["id"], status="ok", keiraRuntimeSHA256="a" * 64,
                            wallpaperEngineRuntimeSHA256="b" * 64, files={})
            for filename in PACKED_ASSETS:
                data = f"{row['id']}/{filename}".encode()
                (path / filename).write_bytes(data)
                manifest["files"][filename] = {"sha256": hashlib.sha256(data).hexdigest()}
            (path / "manifest.json").write_text(json.dumps(manifest))

    @patch("compare_workshop_scenes.subprocess.run")
    def test_stages_only_the_private_viewer_and_ordered_catalog(self, run):
        stage(self.rows, self.packed, self.preview, self.website)
        self.assertEqual((self.preview / "node_modules").resolve(), self.website / "node_modules")
        app = self.preview / "app"
        self.assertFalse((app / "scene-previews.ts").exists())
        self.assertTrue((app / "page.tsx").is_file())
        self.assertFalse((self.preview / "public/media/scene-showcase").exists())
        scenes = json.loads((app / "catalog.json").read_text())
        self.assertEqual([scene["id"] for scene in scenes], ["7654321", "1234567"])
        self.assertEqual(scenes[0]["attribution"], "Artist")
        self.assertEqual(scenes[0]["photograph"], "https://example.org/photo")
        for scene in scenes:
            for asset in scene["comparison"].values():
                self.assertTrue((self.preview / "public" / asset.lstrip("/")).is_file())
        self.assertEqual(run.call_args.kwargs["cwd"], self.preview)

    def test_rejects_a_viewer_symlink_before_writing(self):
        app = self.preview / "app"
        app.mkdir(parents=True)
        target = self.packed / "other"
        (app / "page.tsx").symlink_to(target)
        with self.assertRaisesRegex(ValueError, "symlink"):
            stage(self.rows, self.packed, self.preview, self.website)
        self.assertFalse(target.exists())

    def test_rejects_a_missing_toolchain(self):
        validate_website(self.website)
        (self.website / "node_modules/next/dist/bin/next").unlink()
        with self.assertRaisesRegex(ValueError, "npm ci"):
            validate_website(self.website)

    def test_preserves_configuration_outside_the_preview(self):
        self.preview.mkdir()
        target = self.packed / "other"
        (self.preview / "package.json").symlink_to(target)
        with self.assertRaisesRegex(ValueError, "symlink"):
            stage(self.rows, self.packed, self.preview, self.website)
        self.assertFalse(target.exists())
