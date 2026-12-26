#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Install the private rehearsal on a disposable runner and exercise Launch Services."""
import json
import os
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


def verify_info(info):
    for key, expected in {
        "CFBundleIdentifier": "com.keiraengine.keira",
        "CFBundleShortVersionString": "0.0.2",
        "CFBundleVersion": "3",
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
    manifest = {"title": "Hope", "file": "art.png", "type": "image"}
    image = (ROOT / "Sources/Keira/Resources/KeiraIconSource.png").read_bytes()
    with zipfile.ZipFile(path, "x") as archive:
        archive.writestr("project.json", json.dumps(manifest))
        archive.writestr("art.png", image)
    return manifest, image


def run():
    if (os.environ.get("GITHUB_ACTIONS") != "true" or os.environ.get("HOST") != "github-hosted"
            or platform.machine() != "arm64" or not platform.mac_ver()[0].startswith("26.")):
        raise SystemExit("Use a disposable GitHub-hosted macOS 26 Apple silicon runner")
    support = Path.home() / "Library/Application Support/Keira"
    if APP.exists() or support.exists() or subprocess.run(["pgrep", "-x", "Keira"]).returncode != 1:
        raise SystemExit("Expected a clean Mac without Keira")
    unpacked = Path("unpacked/Keira.app")
    verify_info(plistlib.loads((unpacked / "Contents/Info.plist").read_bytes()))
    if (unpacked / "Contents/Frameworks/Sparkle.framework").exists():
        raise SystemExit("Unexpected automatic updater")
    subprocess.run(["ditto", unpacked, APP], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", APP], check=True)
    fixture = Path.cwd() / "Hope.keirawallpaper"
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
