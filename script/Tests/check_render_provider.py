#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Use a synthetic package and the real host wire protocol, without opening a window."""
import ctypes as c
import json
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import time
import uuid
import zlib


def png():
    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">2I5B", 16, 16, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress((b"\0" + b"\xff" * 64) * 16)) + chunk(b"IEND", b""))


def package(files):
    def integer(n):
        return struct.pack("<I", n)
    def string(data):
        return integer(len(data)) + data
    header = string(b"PKGV0001") + integer(len(files))
    payload = b""
    for key, blob in files.items():
        header += string(key.encode()) + integer(len(payload)) + integer(len(blob))
        payload += blob
    return header + payload


def preview(identifier):
    io = c.CDLL("/System/Library/Frameworks/IOSurface.framework/IOSurface")
    io.IOSurfaceLookup.restype = io.IOSurfaceGetBaseAddress.restype = c.c_void_p
    surface = c.c_void_p(io.IOSurfaceLookup(identifier))
    assert surface and io.IOSurfaceGetWidth(surface) == 640 and io.IOSurfaceGetHeight(surface) == 360

    def pixel():
        assert io.IOSurfaceLock(surface, 1, None) == 0
        try:
            address = io.IOSurfaceGetBaseAddress(surface)
            return c.string_at(address + 180 * io.IOSurfaceGetBytesPerRow(surface) + 320 * 4, 4)
        finally:
            io.IOSurfaceUnlock(surface, 1, None)
    return pixel


def test(app, root):
    project = root / "project.json"
    project.write_text('{"type":"scene","file":"scene.json"}')
    scene = {"general": {"orthogonalprojection": {"width": 640, "height": 360}},
             "objects": [{"id": 1, "image": "white.png", "size": "640 360",
                          "color": {"user": "tint", "value": "1 0 0"}}]}
    (root / "scene.pkg").write_bytes(package({"scene.json": json.dumps(scene).encode(), "white.png": png()}))
    binary = Path(app) / "Contents/MacOS/KeiraSceneRenderer"
    status = root / ("status-%s.json" % uuid.uuid4())
    poster = root / (".scene-first-frame-%s.png" % uuid.uuid4())
    token = str(uuid.uuid4())
    env = dict(SCENE_GUI_PROJECT=str(project), SCENE_GUI_PROFILE_SECONDS="10", SCENE_GUI_MAX_FPS="30",
               KEIRA_SCENE_PROVIDER="1", KEIRA_SCENE_PROTOCOL_VERSION="1", KEIRA_SCENE_STATUS_TOKEN=token,
               KEIRA_SCENE_STATUS_FILE=str(status), KEIRA_SCENE_FALLBACK_SNAPSHOT_PATH=str(poster),
               KEIRA_SCENE_RENDITION_PIXEL_WIDTH="640", KEIRA_SCENE_RENDITION_PIXEL_HEIGHT="360",
               KEIRA_SCENE_PREVIEW_SURFACE="1", KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS="1")
    with subprocess.Popen([str(binary)], env=env, stdin=subprocess.PIPE) as child:
        def send(**payload):
            child.stdin.write(json.dumps(payload).encode() + b"\n")
            child.stdin.flush()

        def wait_for_status(request=None):
            deadline = time.monotonic() + 12
            result = {}
            while time.monotonic() < deadline:
                if status.exists():
                    result = json.loads(status.read_bytes())
                    if result.get("requestToken") == request and result.get("status") in ("ready", "error"):
                        assert result["token"] == token and result["pid"] == child.pid
                        return result
                if child.poll() is not None:
                    raise AssertionError(("Provider exited before receipt", child.returncode, request, result))
                time.sleep(.01)
            raise AssertionError(("Provider receipt timeout", request, result))

        def wait_for_pixel(expected):
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                if pixel() == expected:
                    return
                time.sleep(.01)
            raise AssertionError(("Unexpected preview color", pixel(), expected))

        receipt = wait_for_status()
        assert receipt["status"] == "ready", receipt
        assert receipt["token"] == token and receipt["pid"] == child.pid and receipt["protocolVersion"] == 1
        assert poster.read_bytes()[16:24] == struct.pack(">II", 640, 360)
        pixel = preview(receipt["previewSurfaceID"])
        assert {"live-user-properties-v1", "live-project-switch-v1", "live-muted-v1",
                "live-presentation-v1", "switch-presentation-v1", "async-snapshot-v1"} <= set(receipt["capabilities"])
        assert "host-spectrum-v1" not in receipt["capabilities"]
        red, green, blue = (bytes(v) for v in [(0, 0, 255, 255), (0, 255, 0, 255), (255, 0, 0, 255)])
        wait_for_pixel(red)
        send(command="set-user-properties-v1", properties={"tint": "0 1 0"})
        wait_for_pixel(green)
        presentation = dict(command="set-presentation-v1", outputScalingMode=2, freeFraming=False,
                            horizontalPosition=0, verticalPosition=0, zoom=1, flippedHorizontally=False,
                            imageFilter="none", tintHex="#0000FF", tintStrength=1,
                            brightness=0, contrast=1, saturation=1, hueShift=0, audioVolume=0, playbackRate=1)
        send(**presentation)
        wait_for_pixel(blue)
        send(command="set-muted-v1", muted=False)
        send(**dict(presentation, zoom=100, tintStrength=0))
        other = root / "next"
        other.mkdir()
        bad = other / "project.json"
        bad.write_text('{"type":"application","file":"blocked.exe"}')
        new_poster = root / (".scene-first-frame-%s.png" % uuid.uuid4())
        change = dict(command="load-project-v1", requestToken=str(uuid.uuid4()), projectManifestPath=str(bad),
                      muted=True, properties={}, outputScalingMode=2,
                      presentation=dict(presentation, tintStrength=0), fallbackSnapshotPath=str(new_poster))
        send(**change)
        assert wait_for_status(change["requestToken"])["status"] == "error"
        assert not new_poster.exists()
        wait_for_pixel(blue)
        send(**dict(presentation, tintStrength=0))
        wait_for_pixel(green)
        bad.write_text(project.read_text())
        (other / "scene.pkg").write_bytes((root / "scene.pkg").read_bytes())
        # Exercise repeated off-main first-frame draws, including returning
        # to the original graph after the initial rejected switch.
        for manifest, tint, expected in [(bad, "1 0 0", red), (project, "0 1 0", green)] * 2:
            snapshot = root / (".scene-first-frame-%s.png" % uuid.uuid4())
            change.update(requestToken=str(uuid.uuid4()), projectManifestPath=str(manifest),
                          fallbackSnapshotPath=str(snapshot), properties={"tint": tint})
            send(**change)
            replacement = wait_for_status(change["requestToken"])
            assert replacement["status"] == "ready", replacement
            assert replacement["previewSurfaceID"] == receipt["previewSurfaceID"]
            assert snapshot.read_bytes()[16:24] == struct.pack(">II", 640, 360)
            wait_for_pixel(expected)
        child.stdin.close()
        assert child.wait(timeout=12) == 0
    project.write_text('{"type":"application","file":"start.exe"}')
    status.unlink()
    poster.unlink()
    failed = subprocess.run([str(binary)], env=env, input=b"")
    assert failed.returncode and json.loads(status.read_bytes())["status"] == "error" and not poster.exists()
    print("Verified packed scene, first frame, live controls, rejected-switch rollback, same-PID project switch, exit and application rejection.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        test(sys.argv[1], Path(directory).resolve())
