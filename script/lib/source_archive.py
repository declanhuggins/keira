#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Package the native Keira working tree. This guard supplements provenance review."""
import argparse
import gzip
import io
import os
from pathlib import Path
import re
import tarfile

ROOT = Path(__file__).resolve().parents[2]
FILES = (".gitignore", "README.md",
         "Package.swift", "Package.resolved", "LICENSE", "LICENSING.md", "CONTRIBUTING.md", "SECURITY.md")
DIRECTORIES = (".github", "Companion", "KeiraRenderer", "NativeWallpaperExtension", "ScreenSaver",
               "Sources", "Tests", "docs", "iOS", "script")
NOTICES = {"LICENSE"}
SKIP = {".DS_Store", ".build", ".swiftpm", "build", "dist", "DerivedData", "__pycache__",
        "node_modules", "xcuserdata", ".git"}
EXTENSIONS = set("""swift md sh py js json m plist svg h xcconfig yml in pbxproj css toml entitlements
                    c html icns png mm xcscheme xcprivacy ps1 mjs""".split())
BINARY = {"Sources/Keira/Resources/Keira.icns", "Sources/Keira/Resources/KeiraIconSource.png"}


def source_paths(root):
    for legacy in ("SceneRenderer", "script/scene_renderer/renderer.sh", "script/install_scene_provider.sh"):
        if os.path.lexists(root / legacy):
            raise ValueError("External renderer source found: " + legacy)
    def walk(path):
        if path.is_symlink():
            raise ValueError("Refusing source symlink: " + str(path))
        if path.is_dir():
            if path.name.casefold() in {"third_party", "vendor", "vendored", "external"}:
                raise ValueError("Review vendored code: " + str(path))
            for child in sorted(path.iterdir()):
                if child.name not in SKIP and not child.name.endswith((".pyc", ".xcuserstate", ".tmp")):
                    yield from walk(child)
        elif path.is_file():
            name = path.relative_to(root).as_posix()
            if name != "script/check_website.mjs" and not re.fullmatch(r"script/website_[^/]+\.mjs", name):
                yield name
        else:
            raise ValueError("Missing or non-regular source: " + str(path))
    for item in FILES + DIRECTORIES:
        path = root / item
        if any(parent.is_symlink() for parent in path.parents if parent != root and root in parent.parents):
            raise ValueError("Unsafe source parent: " + item)
        yield from walk(path)


def validate(name, data):
    path = Path(name)
    if name in BINARY:
        if not data.startswith(b"icns" if name.endswith(".icns") else b"\x89PNG\r\n\x1a\n"):
            raise ValueError("Unexpected image format: " + name)
        return
    if name not in NOTICES and name not in FILES and name != "script/lib/KeiraSceneProviderProtocolVersion" and path.suffix[1:] not in EXTENSIONS - {"icns", "png"}:
        raise ValueError("Review unrecognized source: " + name)
    text = data.decode("utf-8")
    if name in NOTICES:
        if not all(s in text for s in ["MIT License", "Copyright (c) 2026 Keira contributors", "Permission is hereby granted", "AS IS"]):
            raise ValueError("Incomplete MIT notice: " + name)
    elif re.match(r"(?i)^(?:licen[cs]e|copying|notice)(?:[.-]|$)", path.name):
        raise ValueError("Review additional license: " + name)
    for match in re.finditer(r"(?m)^\s*(?://|#|/\*|\*)?\s*SPDX-License-Identifier:\s*([^\n]+)", text):
        if match[1].strip().rstrip("*/ ").strip() != "MIT":
            raise ValueError("Non-MIT license identifier: " + name)
    if "\0" in text or re.search(r"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----", text):
        raise ValueError("Invalid source or embedded key: " + name)


def collect(root):
    if (root / ".keira-maintenance").exists():
        raise ValueError("Use a clean distribution checkout")
    entries = []
    for name in source_paths(root):
        path = root / name
        data = path.read_bytes()
        validate(name, data)
        entries.append((name, data, bool(path.stat().st_mode & 0o111)))
    if NOTICES - {entry[0] for entry in entries}:
        raise ValueError("Missing Keira MIT notice")
    return entries


def write_archive(entries, output, prefix):
    if not re.fullmatch(r"Keira(?:-[A-Za-z0-9.]+)?", prefix):
        raise ValueError("Invalid archive prefix")
    with output.open("xb") as raw, gzip.GzipFile(fileobj=raw, filename="", mode="wb", mtime=0) as zipped:
        with tarfile.open(fileobj=zipped, mode="w|") as tar:
            for name, data, executable in entries:
                info = tarfile.TarInfo(prefix + "/" + name)
                info.mode = 0o755 if executable else 0o644
                info.size = len(data)
                tar.addfile(info, io.BytesIO(data))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--prefix", default="Keira")
    args = parser.parse_args()
    items = collect(ROOT)
    if args.output:
        write_archive(items, args.output, args.prefix)
    print("Keira source checks passed for %d files including the MIT notice." % len(items))
