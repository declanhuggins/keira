#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Verify a standard Mac build and its document handler on a disposable Mac."""
import argparse
import json
from pathlib import Path
import platform
import plistlib
import re
import subprocess
import time
import zipfile

APP = Path("/Applications/Keira.app")
ROOT = Path(__file__).resolve().parents[2]
WALLPAPER = "com.keiraengine.keira.wallpaper"


def verify_info(info, version, build):
    for key, expected in {
        "CFBundleIdentifier": "com.keiraengine.keira",
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "LSMinimumSystemVersion": "26.0",
    }.items():
        if info[key] != expected:
            raise ValueError(f"Unexpected {key}: {info[key]}")
    if {"NSBonjourServices", "NSLocalNetworkUsageDescription", "SUFeedURL"} & info.keys():
        raise ValueError("Unexpected pairing or update metadata")
    if [item["LSItemContentTypes"] for item in info["CFBundleDocumentTypes"]] != [[WALLPAPER]]:
        raise ValueError("Only Keira wallpaper documents should be claimed")
    declaration, = info["UTExportedTypeDeclarations"]
    extensions = declaration["UTTypeTagSpecification"]["public.filename-extension"]
    if declaration["UTTypeIdentifier"] != WALLPAPER or extensions != ["keirawallpaper"]:
        raise ValueError("Incorrect wallpaper type registration")


def make_fixture(path):
    manifest = {"title": "Example", "file": "art.png", "type": "image"}
    image = (ROOT / "Sources/Keira/Resources/KeiraIconSource.png").read_bytes()
    with zipfile.ZipFile(path, "x") as archive:
        archive.writestr("project.json", json.dumps(manifest))
        archive.writestr("art.png", image)
    return manifest, image


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Extracted, signed Keira.app without Sparkle")
    parser.add_argument("version", help="Expected release version")
    parser.add_argument("--disposable-mac", action="store_true", required=True,
                        help="Install and launch on a clean test Mac")
    args = parser.parse_args()
    if platform.system() != "Darwin" or platform.machine() != "arm64" or int(platform.mac_ver()[0].split(".")[0]) < 26:
        raise SystemExit("Requires Apple silicon and macOS 26 or later")
    build = subprocess.check_output([ROOT / "script/release.sh", args.version, "--print-build"], text=True).strip()
    support = Path.home() / "Library/Application Support/Keira"
    if APP.exists() or support.exists() or subprocess.run(["pgrep", "-x", "Keira"]).returncode != 1:
        raise SystemExit("Expected a clean Mac without Keira")
    unpacked = args.app.resolve(strict=True)
    subprocess.run(["spctl", "--assess", "--type", "execute", unpacked], check=True)
    verify_info(plistlib.loads((unpacked / "Contents/Info.plist").read_bytes()), args.version, build)
    if (unpacked / "Contents/Frameworks/Sparkle.framework").exists():
        raise SystemExit("Unexpected automatic updater")
    subprocess.run(["ditto", unpacked, APP], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", APP], check=True)
    fixture = Path.cwd() / "Example.keirawallpaper"
    manifest, image = make_fixture(fixture)
    # Register the freshly installed app, then let macOS choose the document handler.
    subprocess.run(["open", APP], check=True)
    deadline = time.monotonic() + 60
    executable = "^" + re.escape(str(APP / "Contents/MacOS/Keira")) + "( |$)"
    while time.monotonic() < deadline:
        if subprocess.run(["pgrep", "-f", executable],
                          stdout=subprocess.DEVNULL).returncode == 0:
            break
        time.sleep(0.5)
    else:
        raise SystemExit("The installed application did not launch")
    subprocess.run(["open", fixture], check=True)
    deadline = time.monotonic() + 60
    while time.monotonic() < deadline:
        imports = list((support / "ImportedWallpapers").glob("Shared-*/project.json"))
        if imports:
            project, = imports
            fixture.unlink()
            if json.loads(project.read_bytes()) != manifest or (project.parent / "art.png").read_bytes() != image:
                raise SystemExit("Shared project differs from its sender's copy")
            subprocess.run(["pgrep", "-f", executable], check=True)
            print("Installed Keira and verified a managed wallpaper after removing the shared file.")
            return
        time.sleep(0.5)
    raise SystemExit("Keira did not import the shared wallpaper")


if __name__ == "__main__":
    run()
