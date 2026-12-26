#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise a built KeiraSceneCheck using only a temporary synthetic snapshot."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import struct
import subprocess
import tempfile
import zlib


def require(condition, message):
    if not condition:
        raise AssertionError(message)


def quadrants_png():
    """Top row red/green, bottom row blue/yellow. Each quadrant is opaque."""
    def chunk(tag, body):
        return struct.pack(">I", len(body)) + tag + body + struct.pack(">I", zlib.crc32(tag + body))

    header = struct.pack(">2I5B", 64, 36, 8, 2, 0, 0, 0)
    top = b"\0" + b"\xff\0\0" * 32 + b"\0\xff\0" * 32
    bottom = b"\0" + b"\0\0\xff" * 32 + b"\xff\xff\0" * 32
    pixels = zlib.compress(top * 18 + bottom * 18)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", pixels) + chunk(b"IEND", b"")


def inventory(root):
    """Detect changed bytes, new files, replacements and writes of identical bytes."""
    entries = {}
    for path in [root, *root.rglob("*")]:
        info = path.lstat()
        value = None
        if path.is_symlink():
            value = os.readlink(path)
        elif path.is_file():
            value = hashlib.sha256(path.read_bytes()).digest()
        entries[path.relative_to(root)] = (info.st_mode, info.st_ino, info.st_mtime_ns, value)
    return entries


def check_frame(path):
    data = path.read_bytes()
    require(len(data) == 640 * 360 * 4, "Expected tightly packed 640×360 BGRA")
    expected = {
        (160, 90): (0, 0, 255, 255),
        (480, 90): (0, 255, 0, 255),
        (160, 270): (255, 0, 0, 255),
        (480, 270): (0, 255, 255, 255),
    }
    for (x, y), bgra in expected.items():
        actual = struct.unpack_from("4B", data, (y * 640 + x) * 4)
        require(actual == bgra, f"BGRA at ({x}, {y}) expected {bgra}, got {actual}")


def check(executable, work):
    snapshot, frames = work / "snapshot", work / "frames"
    frames.mkdir()
    project = snapshot / "group" / "scene"
    project.mkdir(parents=True)
    assets = snapshot / "assets"
    assets.mkdir()
    (assets / "quadrants.png").write_bytes(quadrants_png())
    (project / "project.json").write_text('{"type":"scene","file":"scene.json"}')
    scene = {
        "general": {"orthogonalprojection": {"width": 640, "height": 360}},
        "objects": [{"id": 1, "image": "quadrants.png", "size": "640 360", "origin": "320 180 0"}],
    }
    (project / "scene.json").write_text(json.dumps(scene))
    fade = snapshot / "group" / "fade"
    fade.mkdir()
    (fade / "project.json").write_text('{"type":"scene","file":"scene.json"}')
    fade_keyframes = [{"frame": frame, "value": value} for frame, value in [(0, 0), (10, 0), (30, 1)]]
    fade_layer = dict(scene["objects"][0], id=2, alpha={"value": 0, "animation": {
        "frames": 40, "fps": 10, "mode": "single", "keyframes": fade_keyframes}})
    (fade / "scene.json").write_text(json.dumps(dict(scene, objects=[dict(scene["objects"][0], color="0 0 0"), fade_layer])))
    other = snapshot / "group" / "other"
    other.mkdir()
    (other / "project.json").write_text('{"type":"video","file":"scene.json"}')
    (other / "scene.json").write_text(json.dumps(scene))
    (snapshot / "group" / "linked").symlink_to(project, target_is_directory=True)
    (snapshot / "alias").symlink_to(project.parent, target_is_directory=True)
    (work / "output-link").symlink_to(frames, target_is_directory=True)
    (work / "input-link").symlink_to(snapshot, target_is_directory=True)
    linked_assets = work / "second"
    (linked_assets / "group" / "scene").mkdir(parents=True)
    (linked_assets / "assets").symlink_to(assets, target_is_directory=True)
    for source in project.iterdir():
        (linked_assets / "group" / "scene" / source.name).write_bytes(source.read_bytes())

    key = "group/scene"
    frame = frames / "group_scene.bgra"

    def run(*keys, root=snapshot, output=None, reject=False):
        args = [str(executable), "--snapshot", str(root)]
        if output is not None:
            args.extend(["--frames", str(output)])
        before = [inventory(snapshot), inventory(linked_assets)]
        result = subprocess.run(args + list(keys), cwd=work, capture_output=True,
                                stdin=subprocess.DEVNULL, timeout=30)
        require(before == [inventory(snapshot), inventory(linked_assets)], "The checker modified a snapshot")
        if reject:
            require(result.returncode == 1 and not result.stdout and b"usage:" in result.stderr,
                    f"Expected argument rejection for {keys}, got {result}")
            return []
        require(result.returncode == 0, f"Checker failed for {keys}, got {result}")
        rows = [json.loads(line) for line in result.stdout.splitlines()]
        require([row["name"] for row in rows] == list(keys), f"Unexpected JSON lines {rows}")
        return rows

    # Invalid invocation is distinct from a per-scene failure in a valid batch.
    for unsafe in ["../scene", "group/..", "group/scene/extra", "/group/scene", "group\\scene"]:
        run(unsafe, output=frames, reject=True)
    run(key, key, output=frames, reject=True)
    run(*(f"group/item{i}" for i in range(101)), reject=True)
    run(key, root=work / "input-link", reject=True)
    run(key, output=work / "output-link", reject=True)
    run(key, output=project, reject=True)
    run(key, output=snapshot, reject=True)
    run(key, output=work / "absent", reject=True)

    no_output = inventory(work)
    row, = run(key)
    require("reason" not in row and row.get("static") is True and row.get("black") is False,
            f"Expected a nonblack static scene, got {row}")
    require("firstNonblackSample" not in row, "Static scene should only be checked once")
    fade_row, = run("group/fade")
    require(fade_row.get("black") is True and fade_row.get("moving") is False
            and fade_row.get("firstNonblackSample") == 3, f"Expected a delayed fade, got {fade_row}")
    require(inventory(work) == no_output, "Unexpected files created without --frames")

    linked, = run(key, root=linked_assets, output=frames)
    require(linked.get("reason") and not frame.exists(), "Symlinked assets were accepted")
    rows = run("group/linked", "alias/scene", "group/other", key, output=frames)
    require(all(row.get("reason") for row in rows[:-1]), f"Invalid scenes were accepted {rows}")
    require("reason" not in rows[-1] and rows[-1].get("disabled") == 0, f"Valid scene failed {rows[-1]}")
    require(list(frames.iterdir()) == [frame], "Invalid scenes produced frame files")
    check_frame(frame)

    frame.write_bytes(b"keep this output")
    previous = inventory(frames)
    row, = run(key, output=frames)
    require(row.get("reason") and inventory(frames) == previous, "Existing frame was overwritten")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", type=Path, help="Path to the built KeiraSceneCheck CLI")
    cli = parser.parse_args().executable.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="keira-scene-probe-") as temp:
        check(cli, Path(temp).resolve())
    print("KeiraSceneCheck passed the synthetic scene, BGRA and path safety checks.")
