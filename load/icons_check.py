#!/usr/bin/env python3
"""Check that Factorio icon_size values fit the PNGs named by loaded prototypes."""
import argparse
import gzip
import importlib.util
import json
import os
import posixpath
import re
import sys
import zipfile
import zlib


class InputError(Exception):
    pass


def load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    if spec is None or spec.loader is None:
        raise InputError("cannot load %s" % path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


HERE = os.path.dirname(os.path.abspath(__file__))
sys.dont_write_bytecode = True
FILES_CHECK = load_module("factorio_mod_tools_files_check", os.path.join(HERE, "files_check.py"))
PNG_SIZES = load_module("factorio_mod_tools_png_sizes", os.path.join(HERE, "png_sizes.py"))
CHECK_ASSETS = load_module("factorio_mod_tools_check_assets", os.path.join(HERE, "..", "lua", "check-assets.py"))
BUILTIN_MODS = set(CHECK_ASSETS.GAME_MODS)
INDEX_VERSION = "png-sizes v1"
PNG_PATH = re.compile(r"^__([^/]+)__/(.+)$")

FAMILIES = (
    ("icon", "icon_size", "icons"),
    ("small_icon", "small_icon_size", "small_icons"),
    ("dark_background_icon", "dark_background_icon_size", "dark_background_icons"),
    ("starmap_icon", "starmap_icon_size", "starmap_icons"),
    ("icon_tintable", "icon_tintable_size", "icon_tintables"),
    ("icon_tintable_mask", "icon_tintable_mask_size", "icon_tintable_masks"),
)


def read_tsv(lines, source):
    result = {}
    for number, line in enumerate(lines, start=2):
        if not line:
            continue
        parts = line.split("\t")
        if len(parts) != 3:
            raise InputError("invalid PNG size index row %s:%d" % (source, number))
        path, width_text, height_text = parts
        try:
            width, height = int(width_text), int(height_text)
        except ValueError as error:
            raise InputError("invalid PNG dimensions at %s:%d" % (source, number)) from error
        if width <= 0 or height <= 0 or path in result:
            raise InputError("invalid PNG size index row %s:%d" % (source, number))
        result[path] = (width, height)
    return result


def read_game_sizes(path):
    try:
        with gzip.open(path, "rt", encoding="utf-8") as file:
            lines = file.read().splitlines()
    except (OSError, EOFError) as error:
        raise InputError("cannot read game PNG size index %s (%s)" % (path, error)) from error
    if not lines:
        raise InputError("empty game PNG size index: %s" % path)
    match = re.fullmatch(r"# png-sizes v1 game=([^\s]+)", lines[0])
    if not match:
        raise InputError("unsupported game PNG size index header in %s" % path)
    return match.group(1), read_tsv(lines[1:], path)


def read_mod_sizes(path, expected_sha1):
    try:
        with open(path, encoding="utf-8") as file:
            lines = file.read().splitlines()
    except OSError as error:
        raise InputError("cannot read PNG size index %s (%s)" % (path, error)) from error
    expected = "# %s sha1=%s" % (INDEX_VERSION, expected_sha1)
    if not lines or lines[0] != expected:
        raise InputError("PNG size index header does not match %s" % expected_sha1)
    return read_tsv(lines[1:], path)


def read_lock(path):
    try:
        with open(path, encoding="utf-8") as file:
            lock = json.load(file)
    except (OSError, ValueError) as error:
        raise InputError("cannot read mods lock %s (%s)" % (path, error)) from error
    if not isinstance(lock, dict) or not isinstance(lock.get("mods"), list):
        raise InputError("invalid mods lock: expected a mods list")
    result = {}
    for entry in lock["mods"]:
        if not isinstance(entry, dict) or not isinstance(entry.get("file_name"), str):
            raise InputError("invalid mods lock entry: missing file_name")
        sha1 = entry.get("sha1")
        if not isinstance(sha1, str) or not re.fullmatch(r"[0-9a-fA-F]{40}", sha1):
            continue
        file_name = entry["file_name"]
        if file_name in result and result[file_name] != sha1.lower():
            raise InputError("ambiguous sha1 in mods lock for %s" % file_name)
        result[file_name] = sha1.lower()
    return result


class ModPngReader:
    """Read only referenced PNG headers and reuse open ZIPs across their icon paths."""

    def __init__(self):
        self.archives = {}
        self.entries = {}
        self.cache = {}

    def read(self, mod, relative):
        normal = posixpath.normpath(relative)
        key = (mod.path, normal)
        if key in self.cache:
            return self.cache[key]
        if normal.startswith("../") or normal == ".." or normal.startswith("/") or normal not in mod.files():
            self.cache[key] = (False, None)
            return self.cache[key]
        if os.path.isdir(mod.path):
            path = os.path.join(mod.path, *normal.split("/"))
            try:
                with open(path, "rb") as file:
                    result = (True, PNG_SIZES.png_size(file.read(24)))
            except OSError:
                result = (False, None)
        else:
            try:
                if mod.path not in self.archives:
                    archive = zipfile.ZipFile(mod.path)
                    self.archives[mod.path] = archive
                    self.entries[mod.path] = {
                        name.split("/", 1)[1]: name for name in archive.namelist()
                        if "/" in name and not name.endswith("/")
                    }
                archive = self.archives[mod.path]
                entry = self.entries[mod.path].get(normal)
                if entry is None:
                    result = (False, None)
                else:
                    with archive.open(entry) as file:
                        result = (True, PNG_SIZES.png_size(file.read(24)))
            except (OSError, RuntimeError, zlib.error, zipfile.BadZipFile):
                result = (False, None)
        self.cache[key] = result
        return result

    def close(self):
        for archive in self.archives.values():
            archive.close()


def icon_size(value):
    if isinstance(value, bool):
        return None
    if isinstance(value, int):
        return value
    if isinstance(value, float) and value.is_integer():
        return int(value)
    return None


def top_level_field(proto, known, name):
    return name in proto and (known is None or name in known)


def icon_references(data, api):
    for proto_type in sorted(data):
        if proto_type in FILES_CHECK.DATA_ONLY_TYPES:
            continue
        prototypes = data[proto_type]
        if not isinstance(prototypes, dict):
            continue
        known = api.get(proto_type) if api is not None else None
        for proto_name in sorted(prototypes):
            proto = prototypes[proto_name]
            if not isinstance(proto, dict):
                continue
            tintable_available = top_level_field(proto, known, "icon_tintable")
            for field_name, size_name, layers_name in FAMILIES:
                if field_name == "icon_tintable_mask" and not tintable_available:
                    continue
                if top_level_field(proto, known, layers_name):
                    layers = proto[layers_name]
                    if isinstance(layers, list):
                        for index, layer in enumerate(layers, start=1):
                            if not isinstance(layer, dict) or not isinstance(layer.get("icon"), str):
                                continue
                            value = icon_size(layer.get("icon_size", 64))
                            if value is not None:
                                yield ("%s/%s" % (proto_type, proto_name), "%s[%d]" % (layers_name, index),
                                       layer["icon"], value)
                    continue
                if top_level_field(proto, known, field_name) and isinstance(proto[field_name], str):
                    value = icon_size(proto.get(size_name, 64))
                    if value is not None:
                        yield ("%s/%s" % (proto_type, proto_name), field_name, proto[field_name], value)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dump", required=True, help="data-raw-dump.json from factorio --dump-data")
    parser.add_argument("--mods", required=True, help="the mod directory Factorio loaded")
    parser.add_argument("--sizes", help="directory with <sha1>.tsv PNG size indexes")
    parser.add_argument("--lock", help="mods.lock for the archives in --mods")
    parser.add_argument("--data", help="Factorio data directory with built-in mod PNGs")
    parser.add_argument("--game-sizes", help="lua/game-png-sizes.txt.gz")
    parser.add_argument("--game-version", help="Factorio version used to create the prototype dump")
    parser.add_argument("--api", help="prototype-api.json of the same game version")
    args = parser.parse_args()

    try:
        if bool(args.sizes) != bool(args.lock):
            raise InputError("--sizes and --lock must be used together")
        if not os.path.isfile(args.dump):
            raise InputError("no dump at %s" % args.dump)
        if not os.path.isdir(args.mods):
            raise InputError("no mod directory at %s" % args.mods)
        if args.data and not os.path.isdir(os.path.join(args.data, "base")):
            raise InputError("no base mod in the game data directory %s" % args.data)
        if args.sizes and not os.path.isdir(args.sizes):
            raise InputError("no PNG size index directory at %s" % args.sizes)

        try:
            with open(args.dump, encoding="utf-8") as file:
                data = json.load(file)
        except (OSError, ValueError) as error:
            raise InputError("cannot read prototype dump %s (%s)" % (args.dump, error)) from error
        if not isinstance(data, dict):
            raise InputError("prototype dump must contain a JSON object")

        api = FILES_CHECK.read_api(args.api) if args.api else None
        game_index_version, game_sizes = read_game_sizes(args.game_sizes) if args.game_sizes else (None, None)
        lock = read_lock(args.lock) if args.lock else {}
        mods = FILES_CHECK.index_mods(args.mods, args.data, {})
        indexes = {}
        game_version_mismatch = bool(args.game_version and game_index_version and args.game_version != game_index_version)
        checked, without_size = 0, 0
        no_size_mods = set()
        errors = []
        warnings = []
        png_reader = ModPngReader()

        for where, field, path, size in icon_references(data, api):
            match = PNG_PATH.fullmatch(path)
            if not match or not match.group(2).lower().endswith(".png"):
                continue
            mod_name, relative = match.groups()
            relative = posixpath.normpath(relative)
            if relative == ".." or relative.startswith("../") or relative.startswith("/"):
                continue
            full_path = "__%s__/%s" % (mod_name, relative)
            dimensions = None
            exists = False

            if mod_name in BUILTIN_MODS:
                if game_sizes is not None:
                    dimensions = game_sizes.get(full_path)
                    exists = dimensions is not None
                elif args.data:
                    game_mod = mods.get(mod_name)
                    if game_mod is not None:
                        exists, dimensions = png_reader.read(game_mod, relative)
            else:
                mod = mods.get(mod_name)
                if mod is not None:
                    basename = os.path.basename(mod.path)
                    sha1 = lock.get(basename)
                    if args.sizes and sha1:
                        if sha1 not in indexes:
                            index_path = os.path.join(args.sizes, sha1 + ".tsv")
                            indexes[sha1] = read_mod_sizes(index_path, sha1) if os.path.isfile(index_path) else None
                        index = indexes[sha1]
                        if index is not None and full_path in index:
                            dimensions = index[full_path]
                            exists = True
                    if dimensions is None:
                        exists, dimensions = png_reader.read(mod, relative)

            if dimensions is None:
                if exists:
                    without_size += 1
                    no_size_mods.add(mod_name)
                continue

            checked += 1
            width, height = dimensions
            if size <= width and size <= height:
                continue
            message = ("%s %s icon_size %d does not fit %s (%dx%d); "
                       "a game with graphics stops loading" % (where, field, size, full_path, width, height))
            if mod_name in BUILTIN_MODS and game_version_mismatch:
                warnings.append("warning: %s (PNG size index is for Factorio %s, expected %s)" %
                                (message, game_index_version, args.game_version))
            else:
                errors.append("error: " + message)

        png_reader.close()
        for line in errors + warnings:
            print(line)
        print("icons: %d icons checked, %d without a size" % (checked, without_size))
        if without_size:
            print("note: %d icons without a size index; mods: %s" %
                  (without_size, ", ".join(sorted(no_size_mods))))
        return 1 if errors else 0
    except InputError as error:
        sys.stderr.write("error: %s\n" % error)
        return 2
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, gzip.BadGzipFile) as error:
        sys.stderr.write("error: %s\n" % error)
        return 2


if __name__ == "__main__":
    sys.exit(main())
