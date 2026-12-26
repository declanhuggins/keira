#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Validate the proposed stable tag and prepare the human-readable part of a GitHub draft."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys


def check_history(version, updates, tags, releases):
    tag = "v" + version
    proposed = tuple(map(int, version.split(".")))
    for release in releases:
        if release["tag_name"] == tag:
            raise ValueError(f"{tag} already has a release or draft.")
        if release["draft"] or release["prerelease"]:
            continue
        if not updates and any(a["name"] == "appcast.xml" for a in release["assets"]):
            raise ValueError("An earlier release enabled automatic updates. Keep the signed feed available.")
        tags.add(release["tag_name"])
    for prior in tags:
        if re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", prior) and tuple(map(int, prior[1:].split("."))) >= proposed:
            raise ValueError(f"{tag} must be newer than {prior}.")


def notes(version, updates):
    update = ("This build supports signed automatic updates." if updates else
              "To update, quit Keira and replace your copy in Applications.")
    return f"""## Keira for Mac

**Apple silicon · macOS 26 or later**

Keira is a free, open-source wallpaper app for Mac. Play personal videos, Apple Aerials and supported Wallpaper Engine projects. Rotate favorites on each display, switch wallpapers at sunset and pause when your desktop is covered.

Download **Keira-{version}-macOS-arm64.zip** from Assets. Open the ZIP, drag **Keira.app** into Applications and open it there. This build is signed with Developer ID and notarized by Apple. {update}

To get started, select an Aerial in the Library and press **⌘ Return**. Workshop downloads require a Steam account that owns Wallpaper Engine. Scene playback is experimental and off by default. Some shaders and scripts may render differently.

[Mac guide](https://keiraengine.com/guide/) · [Wallpaper compatibility](https://keiraengine.com/compatibility/) · [Support](https://app.keiraengine.com/support/)

For a source build, use `Keira-{version}-source.tar.gz`. The `SHA256SUMS` file lists checksums for the distribution files. The separate experimental Lock Screen extension is excluded from the app.

<!-- keira-macos-signed-notarized:v{version} -->
"""


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--updates", choices=("0", "1"), required=True)
    args = parser.parse_args()
    # Keep the app build numbering and tag bounds in one place.
    subprocess.run([Path(__file__).with_name("release.sh"), args.version, "--print-build"],
                   stdout=subprocess.DEVNULL, check=True)
    tags = set(subprocess.check_output(["git", "tag", "--list", "v*"], text=True).splitlines())
    history = [release for page in json.load(sys.stdin) for release in page]
    try:
        check_history(args.version, args.updates == "1", tags, history)
    except ValueError as error:
        sys.exit(str(error))
    print(notes(args.version, args.updates == "1"))
