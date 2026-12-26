#!/usr/bin/env python3
"""Capture, align, and stage a private gallery of matched Workshop Scenes."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
from urllib.parse import urlsplit

REPO = Path(__file__).resolve().parents[1]
SCRIPTS = REPO / "script"
PACKED_ASSETS = ("paired.mp4", "keira.webp", "wallpaper-engine.webp")


def outside_checkout(value):
    path = Path(value).expanduser().resolve()
    if path == REPO or path.is_relative_to(REPO) or REPO.is_relative_to(path):
        raise argparse.ArgumentTypeError("Use a separate directory outside the Keira checkout.")
    return path


def load_catalog(path):
    rows = json.loads(path.expanduser().read_text())
    if not isinstance(rows, list) or not rows:
        raise ValueError("The catalog must be a non-empty JSON array.")
    ids = set()
    for row in rows:
        if not isinstance(row, dict) or not all(
            isinstance(row.get(key), str) and row[key].strip() for key in ("id", "title", "author", "alt")
        ):
            raise ValueError("Each catalog entry needs string id, title, author, and alt values.")
        if not re.fullmatch(r"[1-9][0-9]{5,12}", row["id"]) or row["id"] in ids:
            raise ValueError(f"Invalid or duplicate Workshop ID: {row['id']}")
        ids.add(row["id"])
        if ("artworkName" in row) != ("artworkURL" in row):
            raise ValueError(f"Supply both artworkName and artworkURL for {row['id']}.")
        if "artworkURL" in row and (
            not isinstance(row["artworkURL"], str) or urlsplit(row["artworkURL"]).scheme != "https"
            or not urlsplit(row["artworkURL"]).netloc
        ):
            raise ValueError(f"Invalid source artwork link for {row['id']}.")
        for key in ("description", "artworkName", "artworkCreditLabel"):
            if key in row and not isinstance(row[key], str):
                raise ValueError(f"{key} must be text for {row['id']}.")
    return rows


def invoke(script, arguments):
    return subprocess.run([sys.executable, str(SCRIPTS / script), *map(str, arguments)], cwd=REPO).returncode


def capture(args, ids):
    common = ["--fps", args.fps, "--seconds", args.seconds + 1]
    if args.resume:
        common.append("--resume")
    mac = ["--output", args.output / "mac", *common]
    if args.scene_script:
        mac.append("--scene-script")
    if args.runtime:
        mac.extend(["--runtime", args.runtime])
    windows = ["--host", args.host, "--output", args.output / "windows", *common]
    with ThreadPoolExecutor(max_workers=2) as pool:
        mac_result = pool.submit(invoke, "capture_comparison_mac.py", [*mac, *ids])
        windows_result = pool.submit(invoke, "capture_comparison_windows.py", [*windows, *ids])
        return mac_result.result(), windows_result.result()


def verify_renderer_versions(root, ids, fingerprint, renderer, allow_mixed=False):
    versions = set()
    unrecorded = 0
    for scene_id in ids:
        manifest = root / scene_id / "manifest.json"
        if not manifest.is_file():
            raise ValueError(f"Missing {renderer} capture for {scene_id}.")
        digest = json.loads(manifest.read_text(encoding="utf-8-sig")).get(fingerprint)
        if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-fA-F]{64}", digest):
            if allow_mixed and digest is None:
                unrecorded += 1
                continue
            raise ValueError(f"Missing {renderer} executable hash for {scene_id}.")
        versions.add(digest.lower())
    if unrecorded:
        print(f"{unrecorded} archived {renderer} capture(s) lack an executable hash.", file=sys.stderr)
    if len(versions) != 1:
        if allow_mixed:
            print(f"The preview combines {len(versions)} verified {renderer} builds.", file=sys.stderr)
            return
        raise ValueError(f"{renderer} changed during this run. Capture again with one renderer build.")


PREVIEW_CONFIG = ("package.json", "package-lock.json", "next.config.ts", "postcss.config.mjs", "tsconfig.json")


def validate_website(website):
    if not all((website / file).is_file() for file in PREVIEW_CONFIG):
        raise ValueError("Choose a website checkout with the Next.js configuration.")
    if not (website / "node_modules/next/dist/bin/next").is_file():
        raise ValueError("Run npm ci in the website checkout before building a preview.")


def stage(rows, packed, preview, website):
    ids = [row["id"] for row in rows]
    verify_renderer_versions(packed, ids, "keiraRuntimeSHA256", "Keira", allow_mixed=True)
    verify_renderer_versions(packed, ids, "wallpaperEngineRuntimeSHA256", "Wallpaper Engine", allow_mixed=True)
    for row in rows:
        folder = packed / row["id"]
        manifest = json.loads((folder / "manifest.json").read_text())
        if manifest.get("status") != "ok" or manifest.get("id") != row["id"]:
            raise ValueError(f"Invalid comparison manifest for {row['id']}: {row['title']}")
        for file in PACKED_ASSETS:
            with (folder / file).open("rb") as stream:
                digest = hashlib.file_digest(stream, "sha256").hexdigest()
            if digest != manifest["files"][file]["sha256"]:
                raise ValueError(f"Packed asset failed verification: {row['id']}/{file}")
    preview.mkdir(parents=True, exist_ok=True, mode=0o700)
    for directory in ("app", "public"):
        destination = preview / directory
        if not destination.resolve().is_relative_to(preview):
            raise ValueError(f"The preview's {directory} directory points outside the private preview.")
        destination.mkdir(exist_ok=True)
    # Stage only the private viewer. Its paired catalog is independent of the public site.
    template = SCRIPTS / "scene_comparison"
    for filename in ("page.tsx.in", "layout.tsx.in", "comparison.css"):
        destination = preview / "app" / filename.removesuffix(".in")
        if destination.is_symlink():
            raise ValueError(f"Comparison viewer destination is a symlink: {destination}")
        shutil.copyfile(template / filename, destination)
    for file in PREVIEW_CONFIG:
        destination = preview / file
        if destination.is_symlink():
            raise ValueError(f"Preview configuration is a symlink: {destination}")
        shutil.copy2(website / file, destination)
    dependencies = preview / "node_modules"
    source = website / "node_modules"
    if dependencies.is_symlink() or dependencies.exists():
        if dependencies.resolve() != source.resolve():
            raise ValueError("This preview uses a different website toolchain. Choose a fresh directory.")
    else:
        dependencies.symlink_to(source, target_is_directory=True)
    assets = (preview / "public/media/private-comparisons").resolve()
    if not assets.is_relative_to(preview):
        raise ValueError("Comparison media must stay inside the private preview.")
    assets.mkdir(parents=True, exist_ok=True)

    scenes = []
    for row in rows:
        scene_id = row["id"]
        prefix = f"/media/private-comparisons/{scene_id}"
        for filename in PACKED_ASSETS:
            destination = assets / f"{scene_id}-{filename}"
            if destination.is_symlink():
                raise ValueError(f"Comparison asset destination is a symlink: {destination}")
            shutil.copyfile(packed / scene_id / filename, destination)
        thumb = assets / f"{scene_id}-thumb.webp"
        if thumb.is_symlink():
            raise ValueError(f"Comparison thumbnail destination is a symlink: {thumb}")
        subprocess.run(
            ["cwebp", "-quiet", "-q", "78", "-resize", "320", "180", str(assets / f"{scene_id}-keira.webp"),
             "-o", str(thumb)],
            check=True,
        )
        scene = {
            "id": scene_id,
            "title": row["title"],
            "alt": row["alt"],
            "description": row.get("description", ""),
            "attribution": row["author"],
            "source": f"https://steamcommunity.com/sharedfiles/filedetails/?id={scene_id}",
            "thumbnail": f"{prefix}-thumb.webp",
            "comparison": {
                "keira": f"{prefix}-keira.webp",
                "wallpaperEngine": f"{prefix}-wallpaper-engine.webp",
                "clip": f"{prefix}-paired.mp4",
            },
        }
        if "artworkName" in row:
            scene.update(
                photographer=row["artworkName"],
                photograph=row["artworkURL"],
                artworkCreditLabel=row.get("artworkCreditLabel", "Artwork by"),
            )
        scenes.append(scene)

    catalog = preview / "app/catalog.json"
    if catalog.is_symlink():
        raise ValueError(f"Comparison catalog destination is a symlink: {catalog}")
    catalog.write_text(json.dumps(scenes, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    subprocess.run(["node", "node_modules/next/dist/bin/next", "build", "--webpack"], cwd=preview, check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--catalog", type=Path, required=True, help="Ordered JSON catalog of installed Workshop Scene IDs.")
    parser.add_argument("--output", type=outside_checkout, required=True, help="Private run directory.")
    parser.add_argument("--preview", type=outside_checkout, help="Build a private static preview into this directory.")
    parser.add_argument("--website", type=outside_checkout, help="Trusted website checkout with installed Next.js dependencies for --preview.")
    parser.add_argument("--host", default="desktop", help="Authenticated SSH alias for the Windows desktop.")
    parser.add_argument("--runtime", type=Path, help="Keira Scene provider app to capture.")
    parser.add_argument("--scene-script", action="store_true",
                        help="Enable SceneScript for new Keira captures")
    parser.add_argument("--fps", type=int, choices=[30], default=30)
    parser.add_argument("--seconds", type=int, choices=range(3, 13), default=9)
    parser.add_argument("--resume", action="store_true", help="Reuse verified results from this run.")
    stages = parser.add_mutually_exclusive_group()
    stages.add_argument("--reuse-captures", action="store_true", help="Run packing and staging on existing captures.")
    stages.add_argument("--stage-only", action="store_true", help="Build the preview from an already packed run.")
    args = parser.parse_args()
    if args.stage_only and not args.preview:
        parser.error("--stage-only requires --preview.")
    if args.preview and (args.preview.is_relative_to(args.output) or args.output.is_relative_to(args.preview)):
        parser.error("Use separate run and preview directories.")
    if args.preview and not args.website:
        parser.error("--preview requires --website with the Next.js toolchain.")
    try:
        if args.preview:
            for directory in (args.preview, args.output):
                if directory.is_relative_to(args.website) or args.website.is_relative_to(directory):
                    parser.error("Keep capture and preview directories separate from the website checkout.")
            validate_website(args.website)
        rows = load_catalog(args.catalog)
        ids = [row["id"] for row in rows]
        args.output.mkdir(parents=True, exist_ok=True, mode=0o700)
        packed = args.output / "packed"
        if not args.stage_only:
            if not args.reuse_captures:
                mac_status, windows_status = capture(args, ids)
                if mac_status or windows_status:
                    print(f"At least one capture failed (Keira {mac_status}, Windows {windows_status}).",
                          file=sys.stderr)
                    return 1
            verify_renderer_versions(args.output / "mac", ids, "runtimeSHA256", "Keira")
            verify_renderer_versions(args.output / "windows", ids, "rendererHash", "Wallpaper Engine")
            flags = ["--resume"] if args.resume else []
            if invoke("pack_scene_comparison.py", [
                "--mac", args.output / "mac", "--windows", args.output / "windows", "--output", packed,
                "--fps", args.fps, "--seconds", args.seconds, *flags, *ids,
            ]):
                return 1
        if args.preview:
            stage(rows, packed, args.preview, args.website)
            print(f"Private preview: {args.preview / 'out'}")
        return 0
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as exc:
        print(exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
