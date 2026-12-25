# SPDX-License-Identifier: MIT
import re
import tarfile
import tempfile
import unittest
from pathlib import Path
from script.lib import source_archive as archive


class PackagingTests(unittest.TestCase):
    def test_product_names_in_public_sources(self):
        declaration = re.compile(r"\b(?:class|struct|enum|protocol|func|import|interface|implementation|typealias)\s+\w*KEIRA")
        for name in archive.source_paths(archive.ROOT):
            self.assertNotIn("KEIRA", name)
            if name in {"README.md", "LICENSE", "SECURITY.md", "CONTRIBUTING.md", "LICENSING.md"}:
                self.assertNotRegex((archive.ROOT / name).read_text(), r"\bKEIRA\b", name)
            if Path(name).suffix in {".swift", ".h", ".m", ".mm"}:
                self.assertNotRegex((archive.ROOT / name).read_text(), declaration, name)

    def test_current_provider_ships_with_keira_notice(self):
        names = set(archive.source_paths(archive.ROOT))
        self.assertIn("NativeWallpaperExtension/Sources/HostedSurface.swift", names)
        self.assertEqual({name for name in names if Path(name).name.endswith("LICENSE")}, {"LICENSE"})
        self.assertFalse(any(name.startswith("HistoricalNotices/") for name in names))
        with self.assertRaisesRegex(ValueError, "Incomplete MIT notice"):
            archive.validate("LICENSE", b"MIT License Copyright (c) someone else Permission is hereby granted AS IS")

    def test_deterministic_source_and_mode(self):
        with tempfile.TemporaryDirectory() as folder:
            a, b = (Path(folder) / name for name in ("a", "b"))
            entries = [("script/run.sh", b"#!/bin/sh\n", True), ("LICENSE", b"text", False)]
            for output in (a, b):
                archive.write_archive(entries, output, "Keira-1.0.0")
            self.assertEqual(a.read_bytes(), b.read_bytes())
            with tarfile.open(a) as package:
                self.assertEqual([item.mode for item in package], [0o755, 0o644])
            with self.assertRaises(FileExistsError):
                archive.write_archive(entries, a, "Keira")

    def test_unknown_code_and_material(self):
        for path, content in [
            ("Sources/Other.swift", b"// SPDX-License-Identifier: GPL-3.0-only\n"),
            ("Sources/Other.swift", b"/* SPDX-License-Identifier: MIT OR BSD-3-Clause */"),
            ("Sources/Other.swift", b"-----BEGIN " + b"PRIVATE KEY-----"),
            ("docs/import.patch", b"diff"), ("LICENSE", b""),
            ("script/keys.p12", b""), ("Tests/mystery.dylib", b""), ("docs/NOTICE.md", b"additional"),
        ]:
            with self.subTest(path=path), self.assertRaises(ValueError):
                archive.validate(path, content)

    def test_symlinks_and_old_source_are_rejected(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            (root / ".gitignore").symlink_to("outside")
            with self.assertRaisesRegex(ValueError, "symlink"):
                list(archive.source_paths(root))
            (root / "SceneRenderer").mkdir()
            with self.assertRaisesRegex(ValueError, "External"):
                list(archive.source_paths(root))
