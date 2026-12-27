# SPDX-License-Identifier: MIT
"""Finder layout for the Keira installer. Run with dmgbuild."""
from pathlib import Path

app = Path(defines["app"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/Keira.icns")
background = defines["background"]
window_rect = ((150, 150), (600, 340))
icon_size = 112
text_size = 14
icon_locations = {"Keira.app": (152, 197), "Applications": (448, 197)}
