#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare two locally built providers on generated inputs with no live wallpaper session."""
import argparse
import ctypes as c
import hashlib
import json
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import time
import uuid
from check_render_provider import package

WIDTH, HEIGHT = 640, 360
CASES = ("solid", "quadrants", "layers", "flip", "pan", "zoom", "flip-pan", "gradient", "fragment",
         "rotated", "scaled", "cropped", "parent", "property", "alpha", "fit", "fill", "stretch", "clamp",
         "default-property", "animated")
# A minimal test shader pair written for the fixture. The in-tree provider
# supplies its own generic image pass. No Workshop or Steam assets are needed.
VERTEX = """
attribute vec3 a_Position;
attribute vec2 a_TexCoord;
varying vec2 v_TexCoord;
uniform mat4 g_ModelViewProjectionMatrix;
void main() {
    v_TexCoord = a_TexCoord;
    gl_Position = g_ModelViewProjectionMatrix * vec4(a_Position, 1.0);
}
"""
FRAGMENT = """
varying vec2 v_TexCoord;
uniform sampler2D g_Texture0;
void main() {
    gl_FragColor = texture(g_Texture0, v_TexCoord);
}
"""


def words(*values):
    return struct.pack("<%dI" % len(values), *values)


def texture(pixels, width, height, flags=0):
    return (b"TEXV0005\0TEXI0001\0" + words(0, flags, width, height, width, height, 0)
            + b"TEXB0003\0" + words(1, 4294967295, 1, width, height, 0, 0, len(pixels)) + pixels)


def fixture(root, case):
    assets = root / "assets/shaders"
    assets.mkdir(parents=True)
    (assets / "genericimage2.vert").write_text(VERTEX)
    (assets / "genericimage2.frag").write_text(FRAGMENT)
    if case in ("fragment", "animated"):
        (assets / "permutation.vert").write_text(VERTEX)
        body = FRAGMENT.replace("v_TexCoord);", "v_TexCoord).bgra;")
        if case == "animated":
            body = """uniform float g_Time;
varying vec2 v_TexCoord;
uniform sampler2D g_Texture0;
void main() {
    vec4 color = texture(g_Texture0, v_TexCoord);
    gl_FragColor = mix(color, color.bgra, smoothstep(0.5, 0.8, g_Time));
}
"""
        (assets / "permutation.frag").write_text(body)
    properties = {}
    if case in ("property", "default-property"):
        properties["showaccent"] = dict(type="bool", text="Show", value=case == "property")
    (root / "project.json").write_text(json.dumps(dict(title="Keira test scene", type="scene", file="scene.json",
                                                      general={"properties": properties})))
    scene = dict(camera=dict(center="0 0 0", eye="0 0 1", up="0 1 0"),
                 general=dict(orthogonalprojection=dict(width=WIDTH, height=HEIGHT), ambientcolor="1 1 1",
                              skylightcolor="1 1 1", clearcolor="0 0 0"), objects=[])
    red, green, blue, white = (bytes(v) for v in [(255, 0, 0, 255), (0, 255, 0, 255),
                                                   (0, 0, 255, 255), (255, 255, 255, 255)])
    files = {}

    def layer(name, pixels, w=WIDTH, h=HEIGHT, x=320, y=180):
        model = dict(material="materials/%s.json" % name, width=w, height=h)
        shader = "permutation" if case in ("fragment", "animated") else "genericimage2"
        mat = dict(passes=[dict(shader=shader, blending="normal", cullmode="nocull",
                                depthtest="disabled", depthwrite="disabled", textures=[name])])
        scene["objects"].append(dict(id=1 + len(scene["objects"]), name=name, image="models/%s.json" % name,
                                     size="%s %s" % (w, h), origin="%s %s 0" % (x, y), scale="1 1 1",
                                     angles="0 0 0", visible=True))
        files["models/%s.json" % name] = json.dumps(model).encode()
        files["materials/%s.json" % name] = json.dumps(mat).encode()
        files["materials/%s.tex" % name] = texture(pixels, w, h, flags=2 if case == "clamp" else 0)

    if case == "solid":
        layer("plate", red * (WIDTH * HEIGHT))
    elif case == "gradient":
        line = b"".join(bytes((x % 256, (x * 2) % 256, 255 - x % 256, 255)) for x in range(WIDTH))
        layer("plate", line * HEIGHT)
    elif case in ("layers", "rotated", "scaled", "cropped", "property", "default-property", "alpha", "parent"):
        layer("plate", red * (WIDTH * HEIGHT))
        color = bytes((0, 0, 255, 128)) if case == "alpha" else blue
        layer("accent", color * (160 * 90), w=160, h=90, x=160, y=90)
        accent = scene["objects"][-1]
        if case == "rotated":
            accent["angles"] = "0 0 90"
        elif case == "scaled":
            accent["scale"] = "1.5 2 1"
        elif case == "cropped":
            accent["origin"] = "628 350 0"
        elif case in ("property", "default-property"):
            accent["visible"] = dict(user="showaccent", value=True)
        elif case == "parent":
            accent["parent"] = 1
            accent["origin"] = "60 30 0"
    elif case in ("fit", "stretch", "fill", "clamp"):
        scene["general"]["orthogonalprojection"] = dict(width=360, height=360)
        pixels = ((red * 180 + green * 180) * 180 + (blue * 180 + white * 180) * 180)
        layer("plate", pixels, w=360, h=360, x=180, y=180)
    else:
        top = (red * 320 + green * 320) * 180
        bottom = (blue * 320 + white * 320) * 180
        layer("plate", top + bottom)
    files["scene.json"] = json.dumps(scene).encode()
    (root / "scene.pkg").write_bytes(package(files))


def read_frame(identifier):
    api = c.CDLL("/System/Library/Frameworks/IOSurface.framework/IOSurface")
    api.IOSurfaceLookup.restype = api.IOSurfaceGetBaseAddress.restype = c.c_void_p
    surface = c.c_void_p(api.IOSurfaceLookup(identifier))
    if not surface:
        raise RuntimeError("Missing IOSurface")
    try:
        if (api.IOSurfaceGetWidth(surface), api.IOSurfaceGetHeight(surface),
                api.IOSurfaceGetPixelFormat(surface)) != (WIDTH, HEIGHT, int.from_bytes(b"BGRA", "big")):
            raise ValueError("Unexpected preview size or format")
        if api.IOSurfaceLock(surface, 1, None):
            raise RuntimeError("Could not lock preview")
        try:
            start = api.IOSurfaceGetBaseAddress(surface)
            stride = api.IOSurfaceGetBytesPerRow(surface)
            if not start or stride < WIDTH * 4:
                raise ValueError("Invalid preview stride")
            return b"".join(c.string_at(start + y * stride, WIDTH * 4) for y in range(HEIGHT))
        finally:
            api.IOSurfaceUnlock(surface, 1, None)
    finally:
        c.CDLL("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation").CFRelease(surface)


def render(binary, root, case):
    status = root / ("status-%s.json" % uuid.uuid4())
    token = str(uuid.uuid4())
    env = dict(PATH="/usr/bin:/bin", HOME=str(root), TMPDIR=str(root) + "/",
               SCENE_GUI_PROJECT=str(root / "project.json"), SCENE_GUI_MAX_FPS="30",
               SCENE_GUI_PROFILE_SECONDS="3" if case == "animated" else "1",
               SCENE_GUI_ADAPTIVE_FPS="0", SCENE_NOWPLAYING_DISABLE="1",
               SCENE_NOWPLAYING_POLL="0", SCENE_NOWPLAYING_CATALOG_ARTWORK="0", SCENE_WALLPAPER_MUTED="1",
               SCENE_JS_RUNTIME="0", SCENE_AUDIO_LIVE="0", SCENE_AUDIO_DISABLE="1",
               KEIRA_SCENE_PROVIDER="1", KEIRA_SCENE_PROTOCOL_VERSION="1", KEIRA_SCENE_STATUS_TOKEN=token,
               KEIRA_SCENE_STATUS_FILE=str(status), KEIRA_SCENE_RENDITION_PIXEL_WIDTH=str(WIDTH),
               KEIRA_SCENE_RENDITION_PIXEL_HEIGHT=str(HEIGHT), KEIRA_SCENE_PREVIEW_SURFACE="1",
               KEIRA_NATIVE_WALLPAPER_FRAME_PIXELS="1", KEIRA_SCENE_INTERACTION="0", KEIRA_SCENE_ASSETS_DIRECTORY=str(root / "assets"),
               KEIRA_SCENE_OUTPUT_SCALING="2")
    if case in ("flip", "flip-pan"):
        env["KEIRA_SCENE_PRESENTATION_FLIP_X"] = "1"
    if case in ("pan", "flip-pan"):
        env.update(KEIRA_SCENE_PRESENTATION_X="0.25", KEIRA_SCENE_PRESENTATION_Y="-0.25",
                   KEIRA_SCENE_OUTPUT_SCALING="1", KEIRA_SCENE_PRESENTATION_FREE="1")
    if case == "zoom":
        env.update(KEIRA_SCENE_PRESENTATION_ZOOM="0.5", KEIRA_SCENE_OUTPUT_SCALING="1",
                   KEIRA_SCENE_PRESENTATION_FREE="1")
    if case == "fit":
        env["KEIRA_SCENE_OUTPUT_SCALING"] = "1"
    if case == "stretch":
        env["KEIRA_SCENE_OUTPUT_SCALING"] = "0"
    if case == "property":
        env["SCENE_USER_PROPERTY_showaccent"] = "false"
    with (root / "log").open("wb") as log, subprocess.Popen(
            [str(binary)], stdin=subprocess.PIPE, stdout=log, stderr=log, cwd=root, env=env) as proc:
        deadline = time.monotonic() + 15
        while proc.poll() is None and time.monotonic() < deadline:
            if status.exists():
                reply = json.loads(status.read_bytes())
                if reply.get("token") != token or reply.get("pid") != proc.pid or reply.get("protocolVersion") != 1:
                    raise RuntimeError("Unmatched provider receipt")
                if reply.get("status") == "error":
                    raise RuntimeError(reply.get("message", "Provider rejected fixture"))
                if reply.get("status") == "ready":
                    break
            time.sleep(.01)
        else:
            raise RuntimeError("No ready frame")
        pixels = read_frame(reply["previewSurfaceID"])
        if case == "animated":
            # Match the two stable endpoints. The providers need not launch,
            # compile or display the intervening transitions at the same time.
            if pixels[:4] != bytes.fromhex("0000ffff"):
                raise RuntimeError("Missing start of animation")
            deadline = time.monotonic() + 2.5
            while proc.poll() is None and time.monotonic() < deadline:
                time.sleep(.04)
                after = read_frame(reply["previewSurfaceID"])
                if after[:4] == bytes.fromhex("ff0000ff"):
                    break
            else:
                raise RuntimeError("Missing end of animation")
            pixels += after
        proc.stdin.close()
        if proc.wait(timeout=15):
            raise RuntimeError("Provider failed to exit normally")
    if not any(pixels[2::4]) or b"draw skipped" in (root / "log").read_bytes():
        raise RuntimeError("Renderer skipped the synthetic layer")
    return pixels


def capture(case, binary):
    with tempfile.TemporaryDirectory(prefix="keira-fixture-") as directory:
        root = Path(directory).resolve()
        fixture(root, case)
        return render(binary, root, case)


def recorded_reference(path):
    """Read only the reference side of a complete, previously captured run."""
    if not path.is_file() or path.stat().st_size > 1024 * 1024:
        raise ValueError("Expected a small comparison report")
    data = json.loads(path.read_bytes())
    if (data["width"], data["height"]) != (WIDTH, HEIGHT):
        raise ValueError("Reference dimensions differ")
    rows = data["results"]
    if [row["case"] for row in rows] != list(CASES):
        raise ValueError("Reference must contain every case in order")
    reference = data["binarySHA256"][0]
    digests = {}
    for row in rows:
        case = row["case"]
        if row["frames"] != (2 if case == "animated" else 1):
            raise ValueError(f"Unexpected reference frame count for {case}")
        digests[case] = row["sha256"][0]
    if not all(re.fullmatch("[0-9a-f]{64}", value) for value in [reference, *digests.values()]):
        raise ValueError("Invalid reference digest")
    return reference, digests


def compare(case, binaries, recorded=None):
    if recorded is not None:
        pixels = capture(case, binaries[-1])
        digest = hashlib.sha256(pixels).hexdigest()
        match = digest == recorded[case]
        # Hashes prove equality. Only raw frames can quantify mismatches.
        return dict(case=case, frames=len(pixels) // (WIDTH * HEIGHT * 4),
                    differentPixels=0 if match else None, matchesReference=match,
                    sha256=[recorded[case], digest])
    images = [capture(case, binary) for binary in binaries]
    a, b = images
    errors = [abs(x - y) for x, y in zip(a, b)]
    changed = sum(x != y for x, y in zip(memoryview(a).cast("I"), memoryview(b).cast("I")))
    return dict(case=case, frames=len(a) // (WIDTH * HEIGHT * 4), differentPixels=changed, maxChannelError=max(errors),
                meanChannelError=round(sum(errors) / len(errors), 6),
                sha256=[hashlib.sha256(image).hexdigest() for image in images])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--reference", type=Path, help="Launch a locally built compatibility provider .app")
    source.add_argument("--recorded-reference", type=Path, help="Read saved reference hashes without launching it")
    parser.add_argument("--candidate", type=Path, required=True, help="In-tree provider .app")
    parser.add_argument("--report", type=Path, help="Write JSON to a new file outside source directories")
    args = parser.parse_args()
    binaries = []
    for app in (args.reference, args.candidate):
        if app:
            directory = app.resolve() / "Contents/MacOS"
            binary = directory / "KeiraSceneRenderer"
            binaries.append(binary if binary.is_file() else directory / "KEIRASceneRenderer")
    hashes = [hashlib.sha256(path.read_bytes()).hexdigest() for path in binaries]
    recorded = None
    if args.recorded_reference:
        try:
            reference, recorded = recorded_reference(args.recorded_reference)
        except (OSError, ValueError, IndexError, TypeError, KeyError) as exc:
            parser.error(f"Incomplete recorded reference: {exc}")
        hashes.insert(0, reference)
    if hashes[0] == hashes[1]:
        parser.error("Comparison requires two different builds")
    rows = []
    for case in CASES:
        try:
            row = compare(case, binaries, recorded)
        except (RuntimeError, OSError, ValueError, KeyError, subprocess.SubprocessError) as exc:
            row = dict(case=case, error=str(exc))
        rows.append(row)
        outcome = "digest mismatch" if row.get("matchesReference") is False else f"{row.get('differentPixels')} differing pixels"
        print(case, row.get("error", outcome), flush=True)
    if args.report:
        with args.report.open("x") as output:
            json.dump(dict(width=WIDTH, height=HEIGHT, binarySHA256=hashes, results=rows,
                           recordedReference=recorded is not None), output, indent=2)
    return int(any(row.get("differentPixels") != 0 for row in rows))


if __name__ == "__main__":
    raise SystemExit(main())
