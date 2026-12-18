#!/usr/bin/env python3
"""Index PNG dimensions in Factorio mod archives, mod folders, and game data."""
import argparse
import gzip
import hashlib
import importlib.util
import json
import os
import struct
import sys
import zipfile
import zlib
from pathlib import Path
from typing import Dict, Optional, Tuple

sys.dont_write_bytecode = True

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
INDEX_VERSION = "png-sizes v1"


def png_size(head: bytes) -> Optional[Tuple[int, int]]:
    """Return the dimensions in a PNG IHDR header, or None for a non-PNG/empty file."""
    if len(head) < 24 or head[:8] != PNG_SIGNATURE or head[8:12] != b"\x00\x00\x00\r" or head[12:16] != b"IHDR":
        return None
    width, height = struct.unpack(">II", head[16:24])
    return (width, height) if width > 0 and height > 0 else None


def _read_info_dir(path):
    with open(os.path.join(path, "info.json"), encoding="utf-8") as file:
        info = json.load(file)
    name = info.get("name")
    if not isinstance(name, str) or not name:
        raise ValueError("info.json has no mod name")
    return name


def _read_info_zip(path):
    with zipfile.ZipFile(path) as archive:
        entries = sorted(name for name in archive.namelist()
                         if name.count("/") == 1 and name.endswith("/info.json"))
        if not entries:
            raise ValueError("ZIP has no top-level info.json")
        info = json.loads(archive.read(entries[0]))
    name = info.get("name")
    if not isinstance(name, str) or not name:
        raise ValueError("info.json has no mod name")
    return name, entries[0].split("/", 1)[0]


def _size_in_file(path):
    with open(path, "rb") as file:
        return png_size(file.read(24))


def index_zip(path) -> Dict[str, Tuple[int, int]]:
    """Return dimensions for non-empty PNGs in a mod ZIP, keyed by __mod__/path."""
    mod_name, root = _read_info_zip(path)
    prefix = root + "/"
    result = {}
    with zipfile.ZipFile(path) as archive:
        for entry in archive.namelist():
            if not entry.startswith(prefix) or entry.endswith("/"):
                continue
            relative = entry[len(prefix):]
            if not relative.lower().endswith(".png"):
                continue
            with archive.open(entry) as file:
                size = png_size(file.read(24))
            if size is not None:
                result["__%s__/%s" % (mod_name, relative)] = size
    return result


def index_dir(path) -> Dict[str, Tuple[int, int]]:
    """Return dimensions for non-empty PNGs in a mod folder, keyed by __mod__/path."""
    mod_name = _read_info_dir(path)
    result = {}
    for root, _, names in os.walk(path, followlinks=True):
        for name in names:
            if not name.lower().endswith(".png"):
                continue
            absolute = os.path.join(root, name)
            relative = os.path.relpath(absolute, path).replace(os.sep, "/")
            size = _size_in_file(absolute)
            if size is not None:
                result["__%s__/%s" % (mod_name, relative)] = size
    return result


def _sha1(path):
    digest = hashlib.sha1()
    with open(path, "rb") as file:
        for block in iter(lambda: file.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def _load_check_assets():
    path = os.path.join(os.path.dirname(__file__), "..", "lua", "check-assets.py")
    spec = importlib.util.spec_from_file_location("factorio_mod_tools_check_assets", path)
    if spec is None or spec.loader is None:
        raise ValueError("cannot load lua/check-assets.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def _game_index(data):
    check_assets = _load_check_assets()
    if not os.path.isdir(os.path.join(data, "base", "graphics")):
        raise ValueError("%s has no base/graphics; give the data folder of a game with graphics" % data)
    result = {}
    for mod in check_assets.GAME_MODS:
        mod_dir = os.path.join(data, mod)
        for root, _, names in os.walk(mod_dir, followlinks=True):
            for name in names:
                if not name.lower().endswith(".png"):
                    continue
                absolute = os.path.join(root, name)
                relative = os.path.relpath(absolute, mod_dir).replace(os.sep, "/")
                size = _size_in_file(absolute)
                if size is not None:
                    result["__%s__/%s" % (mod, relative)] = size
    return result, check_assets.game_version(Path(data))


def _write_text_index(path, header, sizes):
    with open(path, "w", encoding="utf-8", newline="\n") as file:
        file.write("# %s\n" % header)
        for name, (width, height) in sorted(sizes.items()):
            file.write("%s\t%d\t%d\n" % (name, width, height))


def _write_game_index(path, header, sizes):
    with open(path, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", compresslevel=9, mtime=0) as file:
            lines = ["# %s" % header]
            lines.extend("%s\t%d\t%d" % (name, width, height) for name, (width, height) in sorted(sizes.items()))
            file.write(("\n".join(lines) + "\n").encode("utf-8"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    index = commands.add_parser("index", help="index PNGs in one mod ZIP")
    index.add_argument("zip")
    index.add_argument("--out", required=True)
    game = commands.add_parser("game", help="index PNGs in the built-in game mods")
    game.add_argument("data")
    game.add_argument("--out", required=True)
    args = parser.parse_args()

    try:
        if args.command == "index":
            if not os.path.isfile(args.zip):
                raise ValueError("no ZIP at %s" % args.zip)
            sizes = index_zip(args.zip)
            _write_text_index(args.out, "%s sha1=%s" % (INDEX_VERSION, _sha1(args.zip)), sizes)
            print("%s: %d PNGs" % (args.out, len(sizes)))
        else:
            sizes, version = _game_index(args.data)
            _write_game_index(args.out, "%s game=%s" % (INDEX_VERSION, version), sizes)
            print("%s: %d PNGs of Factorio %s" % (args.out, len(sizes), version))
    except (OSError, RuntimeError, ValueError, KeyError, json.JSONDecodeError, zlib.error, zipfile.BadZipFile) as error:
        sys.stderr.write("error: %s\n" % error)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
