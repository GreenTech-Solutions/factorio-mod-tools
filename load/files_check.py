#!/usr/bin/env python3
"""Check that every file a prototype names (__mod__/path.png, .ogg and the like) exists.

Headless Factorio loads no sprites and no sounds, so a load test never reports `File ... not found`.
This reads data-raw-dump.json (from --dump-data), finds every "__mod__/....ext" string and looks the
file up in the enabled mods (folder or ZIP, the mod's root folder inside the ZIP) and in the game data
directory (__base__, __core__, __space-age__ and the other built-in mods). The headless build ships no
images and sounds of the game: --game-list names a list of them (lua/game-assets.txt.gz, lines
"<mod>/<path>"). When given, the list is always read and supplements files found on disk; without
either, such paths into the built-in mods are not checked. The lookup is case-sensitive, as on Linux.

A missing file fails the check when the game loads it. Paths the game never reads are skipped: `icon`
beside `icons`, `filename` beside `stripes` or `layers`, `filenames` past the frames a sprite needs.
A missing file only in a field the game ignores (a property the prototype does not have, given
prototype-api.json) or in `vehicle_impact_sound` (the game starts without it) is a warning.

  files_check.py --dump data-raw-dump.json --mods <mod directory> --data <game data directory>
                 [--game-list game-assets.txt.gz] [--game-version VERSION] [--api prototype-api.json]

Exit code: 0 no missing file the game loads, 1 some are missing, 2 bad arguments or unreadable input.
"""
import argparse
import gzip
import json
import math
import os
import posixpath
import re
import sys
import zipfile

# A string that is a whole file path under a mod: "__name__/dir/file.ext".
PATH = re.compile(rb'"__([^"\\/]+)__/([^"\\]+\.([A-Za-z0-9]{2,5}))"(?!\s*:)')
# Console-only files: the PC builds of the game ship none of them.
IGNORED_EXTENSIONS = {"bnvib"}
# Fields whose missing sound files the game starts without (2.1: many mods still name the 1.1 file
# __base__/sound/car-metal-impact.ogg there).
TOLERATED_FIELDS = {"vehicle_impact_sound"}
# Prototypes that hold data for scripts: the game reads no file named in them.
DATA_ONLY_TYPES = {"mod-data"}
# The images and sounds a headless build leaves out of its data directory.
ASSET_EXTENSIONS = {"png", "jpg", "ogg", "wav"}
SHOWN_REFERENCES = 5

LOADED, TOLERATED, SKIPPED = "loaded", "tolerated", "skipped"


def fail(message):
    sys.stderr.write("error: %s\n" % message)
    sys.exit(2)


def read_info(path):
    if os.path.isdir(path):
        with open(os.path.join(path, "info.json"), encoding="utf-8") as file:
            return json.load(file)
    with zipfile.ZipFile(path) as mod_zip:
        entry = next(name for name in mod_zip.namelist() if name.count("/") == 1 and name.endswith("/info.json"))
        return json.loads(mod_zip.read(entry))


class Mod:
    """The files of one mod: a folder (walked once) or a ZIP (its name list)."""

    def __init__(self, path, extra=()):
        self.path = path
        self._files = None
        self.extra = set(extra)

    def files(self):
        if self._files is None:
            files = set()
            if os.path.isdir(self.path):
                for root, _, names in os.walk(self.path, followlinks=True):
                    relative = os.path.relpath(root, self.path)
                    prefix = "" if relative == "." else relative.replace(os.sep, "/") + "/"
                    files.update(prefix + name for name in names)
            else:
                with zipfile.ZipFile(self.path) as mod_zip:
                    for name in mod_zip.namelist():
                        if "/" in name and not name.endswith("/"):
                            files.add(name.split("/", 1)[1])
            self._files = files | self.extra
        return self._files


def enabled_mods(mods_dir):
    listed = os.path.join(mods_dir, "mod-list.json")
    if not os.path.isfile(listed):
        return None
    with open(listed, encoding="utf-8") as file:
        return {mod["name"] for mod in json.load(file).get("mods", []) if mod.get("enabled", True)}


def numeric_version(version):
    """Return a numeric version as a tuple, or None when it cannot be compared."""
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version):
        return None
    return tuple(int(part) for part in version.split("."))


def read_game_list(path):
    """({built-in mod: set of paths}, source description, Factorio version in the header)."""
    listed = {}
    with gzip.open(path, "rt", encoding="utf-8") if path.endswith(".gz") else open(path, encoding="utf-8") as file:
        lines = file.read().splitlines()
    for line in lines:
        if line and not line.startswith("#") and "/" in line:
            mod, rest = line.split("/", 1)
            listed.setdefault(mod, set()).add(rest)
    header = re.fullmatch(r"# Factorio ([^\s]+)", lines[0]) if lines else None
    version = header.group(1) if header else None
    return listed, (lines[0].lstrip("# ") if lines and lines[0].startswith("#") else path), version


def index_mods(mods_dir, data_dir, game_list):
    mods = {}
    enabled = enabled_mods(mods_dir)
    if data_dir:
        for name in sorted(os.listdir(data_dir)):
            if name not in {"core", "base"} and enabled is not None and name not in enabled:
                continue
            if os.path.isfile(os.path.join(data_dir, name, "info.json")) or name == "core":
                mods[name] = Mod(os.path.join(data_dir, name), game_list.get(name, ()))
    selected_versions = {}
    for entry in sorted(os.listdir(mods_dir)):
        path = os.path.join(mods_dir, entry)
        if not (os.path.isdir(path) or entry.endswith(".zip")):
            continue
        try:
            info = read_info(path)
        except (OSError, ValueError, StopIteration, zipfile.BadZipFile):
            continue
        name = info.get("name")
        if not name or (enabled is not None and name not in enabled):
            continue
        version = numeric_version(info.get("version"))
        is_folder = os.path.isdir(path)
        if name in selected_versions:
            current_version, current_is_folder = selected_versions[name]
            if version is None or current_version is None:
                continue
            if version < current_version or (version == current_version and (not is_folder or current_is_folder)):
                continue
        selected_versions[name] = (version, is_folder)
        mods[name] = Mod(path)
    return mods


def read_api(path):
    """Top-level property names of each prototype type, parents included; None without the file."""
    if not path:
        return None
    try:
        with open(path, encoding="utf-8") as file:
            api = json.load(file)
    except (OSError, ValueError) as error:
        sys.stderr.write("warning: cannot read %s (%s); every field counts as loaded\n" % (path, error))
        return None
    by_name = {proto["name"]: proto for proto in api.get("prototypes", [])}

    def properties(name):
        names = set()
        while name in by_name:
            names.update(prop["name"] for prop in by_name[name].get("properties", []))
            name = by_name[name].get("parent")
        return names

    return {proto["typename"]: properties(proto["name"]) for proto in by_name.values() if proto.get("typename")}


def frames_needed(sprite):
    """How many of a `filenames` list the game reads, or None when that cannot be told."""
    try:
        per_line = int(sprite.get("line_length", 0))
        lines = int(sprite["lines_per_file"])
    except (KeyError, TypeError, ValueError):
        return None
    if per_line <= 0 or lines <= 0:
        return None
    frames = max(int(sprite.get("frame_count", 1) or 1), int(sprite.get("variation_count", 1) or 1))
    frames *= max(int(sprite.get("direction_count", 1) or 1), 1)
    return math.ceil(frames / (per_line * lines))


def references(data, wanted, api):
    """Yield (path, "type/name", "field.path", state) for every string in data.raw that is a wanted path."""
    for proto_type, prototypes in data.items():
        if not isinstance(prototypes, dict):
            continue
        known = api.get(proto_type) if api else None
        start = TOLERATED if proto_type in DATA_ONLY_TYPES else LOADED
        for proto_name, prototype in prototypes.items():
            if isinstance(prototype, dict):
                yield from walk(prototype, start, "%s/%s" % (proto_type, proto_name), wanted, known)


def walk(prototype, state, where, wanted, known):
    """known: the prototype's property names; a field it lacks is not read by the game."""
    stack = [(prototype, "", state, known)]
    while stack:
        value, field, state, top_known = stack.pop()
        if isinstance(value, str):
            if value in wanted:
                yield value, where, field, state
        elif isinstance(value, list):
            for index, item in enumerate(value):
                stack.append((item, "%s[%d]" % (field, index + 1), state, None))
        elif isinstance(value, dict):
            needed = frames_needed(value) if "filenames" in value else None
            for key, item in value.items():
                item_state = state
                if state == LOADED and (key in TOLERATED_FIELDS or (top_known is not None and key not in top_known)):
                    item_state = TOLERATED
                if "layers" in value and key != "layers":
                    item_state = SKIPPED  # a sprite with layers reads nothing else
                elif key == "filename" and ("stripes" in value or "filenames" in value):
                    item_state = SKIPPED
                elif key == "icon" and "icons" in value:
                    item_state = SKIPPED
                elif key == "small_icon" and "small_icons" in value:
                    item_state = SKIPPED
                elif key == "filename" and "variations" in value:
                    item_state = SKIPPED
                sub = "%s.%s" % (field, key) if field else str(key)
                if key == "filenames" and isinstance(item, list) and needed is not None:
                    for index, name in enumerate(item):
                        stack.append((name, "%s[%d]" % (sub, index + 1), SKIPPED if index >= needed else item_state, None))
                else:
                    stack.append((item, sub, item_state, None))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--dump", required=True, help="data-raw-dump.json from factorio --dump-data")
    parser.add_argument("--mods", required=True, help="the mod directory the game loaded (mod-list.json picks the enabled mods)")
    parser.add_argument("--data", help="the game data directory holding base, core, space-age and the other built-in mods")
    parser.add_argument("--game-list", help="list of the images and sounds of the built-in mods, for a data directory without them")
    parser.add_argument("--game-version", help="Factorio version used to create the prototype dump")
    parser.add_argument("--api", help="prototype-api.json of the same game version: fields a prototype does not have are ignored")
    args = parser.parse_args()
    if not os.path.isfile(args.dump):
        fail("no dump at %s" % args.dump)
    if not os.path.isdir(args.mods):
        fail("no mod directory at %s" % args.mods)
    if args.data and not os.path.isdir(os.path.join(args.data, "base")):
        fail("no base mod in the game data directory %s" % args.data)

    # A byte scan first: the full JSON is read only when some file is missing.
    with open(args.dump, "rb") as file:
        raw = file.read()
    paths = set()
    for match in PATH.finditer(raw):
        if match.group(3).decode("ascii").lower() not in IGNORED_EXTENSIONS:
            paths.add((match.group(1).decode("utf-8"), match.group(2).decode("utf-8")))
    del raw

    has_game_graphics = bool(args.data and os.path.isdir(os.path.join(args.data, "base", "graphics")))
    game_list, game_assets, list_version = {}, None, None
    if args.game_list:
        game_list, list_source, list_version = read_game_list(args.game_list)
        game_assets = "the game files and %s" % list_source if has_game_graphics else list_source
    elif has_game_graphics:
        game_assets = "the game files"
    list_version_mismatch = bool(args.game_version and list_version and args.game_version != list_version)
    mods = index_mods(args.mods, args.data, game_list)
    builtin = {name for name, mod in mods.items() if args.data and mod.path.startswith(os.path.join(args.data, ""))}
    missing = {}
    stale_builtin_missing = set()
    unchecked = 0
    for mod_name, relative in sorted(paths):
        full = "__%s__/%s" % (mod_name, relative)
        if mod_name in builtin and game_assets is None and relative.rsplit(".", 1)[-1].lower() in ASSET_EXTENSIONS:
            unchecked += 1
            continue
        mod = mods.get(mod_name)
        if mod is None:
            missing[full] = "mod %s is not loaded" % mod_name
            continue
        normal = posixpath.normpath(relative)
        files = mod.files()
        if normal in files:
            continue
        lower = normal.lower()
        near = next((name for name in files if name.lower() == lower), None)
        missing[full] = ("differs in case from %s" % near) if near else "no such file in %s" % os.path.basename(mod.path)
        if list_version_mismatch and mod_name in builtin:
            stale_builtin_missing.add(full)

    checked = "%d paths in %d mods" % (len(paths) - unchecked, len({mod for mod, _ in paths}))
    if game_assets:
        checked += ", built-in mods from %s" % game_assets
    elif unchecked:
        checked += ", %d images and sounds of the built-in mods not checked (no --game-list)" % unchecked
    if not missing:
        print("files: %s, none missing" % checked)
        return 0

    with open(args.dump, encoding="utf-8") as file:
        data = json.load(file)
    found = {}
    for path, prototype, field, state in references(data, missing, read_api(args.api)):
        found.setdefault(path, []).append((state, "%s %s" % (prototype, field)))
    del data

    errors, warnings = [], []
    stale_warnings = set()
    for path in sorted(missing):
        refs = found.get(path, [])
        states = {state for state, _ in refs}
        if not refs or LOADED in states:
            if path in stale_builtin_missing:
                warnings.append(path)
                stale_warnings.add(path)
            else:
                errors.append(path)
        elif TOLERATED in states:
            warnings.append(path)

    def show(label, path, state):
        print("%s %s (%s)" % (label, path, missing[path]))
        refs = sorted(ref for ref_state, ref in found.get(path, []) if state is None or ref_state == state)
        for ref in refs[:SHOWN_REFERENCES]:
            print("  %s" % ref)
        if len(refs) > SHOWN_REFERENCES:
            print("  and %d more" % (len(refs) - SHOWN_REFERENCES))

    for path in warnings:
        if path in stale_warnings:
            show("warning: missing built-in file (list for Factorio %s, game is Factorio %s):"
                 % (list_version, args.game_version), path, None)
        else:
            show("warning: missing, the game starts without it:", path, TOLERATED)
    for path in errors:
        show("missing", path, LOADED)
    skipped = len(missing) - len(errors) - len(warnings)
    print("files: %s, %d missing, %d in ignored fields, %d never read" % (checked, len(errors), len(warnings), skipped))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
