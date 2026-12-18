#!/usr/bin/env python3
"""Prepare assets for a new immutable wallpaper release without any network calls."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import shutil

SOURCE = Path(__file__).resolve().parent
RELEASES = "https://github.com/yueseqaz/SakuraWallpaper/releases/download"
WALLPAPER_MAX = 256 * 1024 * 1024
THUMBNAIL_MAX = 2 * 1024 * 1024
IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".webp", ".heic", ".heif", ".bmp", ".tiff"}
MEDIA_EXTENSIONS = IMAGE_EXTENSIONS | {".gif", ".mp4", ".m4v", ".mov"}


def checked_file(path, extensions, maximum):
    if path.suffix.lower() not in extensions or not path.is_file():
        raise ValueError(f"Unsupported or missing file: {path}")
    if not 0 < path.stat().st_size <= maximum:
        raise ValueError(f"File is empty or too large: {path}")
    return path


def digest(path):
    with path.open("rb") as media:
        result = hashlib.sha256()
        for chunk in iter(lambda: media.read(1024 * 1024), b""):
            result.update(chunk)
    return result.hexdigest()


def prepare(manifest, tag, output):
    if not re.fullmatch(r"wallpapers-[a-zA-Z0-9][a-zA-Z0-9._-]*", tag):
        raise ValueError("Release tag must begin with wallpapers-, e.g. wallpapers-2026.12.18")
    catalog = json.loads((SOURCE / "catalog.json").read_text(encoding="utf-8"))
    entries = json.loads(manifest.read_text(encoding="utf-8"))
    if not isinstance(entries, list) or not 1 <= len(entries) <= 500:
        raise ValueError("A batch must contain 1–500 wallpapers (two assets per wallpaper).")
    tags = {entry["id"] for entry in catalog["tags"]}
    for item in catalog["wallpapers"]:
        if any(f"/{tag}/" in item[key] for key in ("thumbnail", "download")):
            raise ValueError("The catalog already uses that release tag; choose a fresh tag.")
    ids = set()
    uploads = []
    records = []
    for entry in entries:
        ident = entry["id"]
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", ident) or ident in ids:
            raise ValueError(f"Invalid or repeated wallpaper ID: {ident}")
        ids.add(ident)
        title = entry["title"].strip()
        if not title or any(type(entry[key]) is not int or entry[key] <= 0 for key in ("width", "height")):
            raise ValueError(f"{ident}: provide a title and positive integer dimensions.")
        labels = entry["tags"]
        if not isinstance(labels, list) or not labels or len(set(labels)) != len(labels) or not set(labels) <= tags:
            raise ValueError(f"{ident}: provide distinct tag IDs defined in catalog.json.")
        original = checked_file(manifest.parent / entry["file"], MEDIA_EXTENSIONS, WALLPAPER_MAX)
        preview = checked_file(manifest.parent / entry["thumbnail"], IMAGE_EXTENSIONS, THUMBNAIL_MAX)
        original_name = f"{ident}.original{original.suffix.lower()}"
        preview_name = f"{ident}.preview{preview.suffix.lower()}"
        uploads.extend([(original, original_name), (preview, preview_name)])
        records.append({
            "id": ident, "title": title, "width": entry["width"], "height": entry["height"],
            "bytes": original.stat().st_size, "tags": labels,
            "thumbnail": f"{RELEASES}/{tag}/{preview_name}",
            "download": f"{RELEASES}/{tag}/{original_name}", "sha256": digest(original),
        })
    catalog["wallpapers"] = records + [item for item in catalog["wallpapers"] if item["id"] not in ids]
    result = json.dumps(catalog, ensure_ascii=False, indent=2) + "\n"
    if len(result.encode("utf-8")) > 2 * 1024 * 1024:
        raise ValueError("The merged catalog exceeds the app's 2 MiB limit.")
    output.mkdir()
    assets = output / "assets"
    assets.mkdir()
    for source, filename in uploads:
        shutil.copyfile(source, assets / filename)
    # Detect accidental edits to a source file between hashing and copying.
    for record in records:
        copied = assets / record["download"].rsplit("/", 1)[-1]
        if copied.stat().st_size != record["bytes"] or digest(copied) != record["sha256"]:
            raise ValueError(f"Source changed during preparation: {copied.name}")
    (output / "catalog.json").write_text(result, encoding="utf-8")
    print(f"Prepared {len(records)} wallpapers for {tag}: {assets}")
    print(f"After the assets are public, replace wallpaper-source/catalog.json with {output / 'catalog.json'}.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="Local batch JSON with paths relative to it")
    parser.add_argument("tag", help="New wallpaper release tag")
    parser.add_argument("output", type=Path, help="New, nonexistent output directory")
    args = parser.parse_args()
    try:
        prepare(args.manifest, args.tag, args.output)
    except (OSError, ValueError, KeyError, TypeError) as error:
        parser.exit(1, f"Could not prepare release: {error}\n")


if __name__ == "__main__":
    main()
