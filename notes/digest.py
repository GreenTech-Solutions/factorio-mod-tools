#!/usr/bin/env python3
"""Summarize changes that may affect an already running save."""
import collections
import json
import re
import subprocess
import sys


DEPENDENCY = re.compile(r"^\s*(!|\?|\(\?\)|~|\+)?\s*(.+?)\s*(?:(<=|>=|<|>|=)\s*([\d.]+)\s*)?$")
SETTING_NAME = re.compile(r'\bname\s*=\s*"((?:[^"\\]|\\.)*)"')
DEFAULT_VALUE = re.compile(r"\bdefault_value\s*=")
STORAGE_ASSIGNMENT = re.compile(r"\bstorage\s*\.\s*([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)")
EVENT_HANDLERS = (
    "on_configuration_changed",
    "on_init",
    "on_load",
    "script.on_event",
    "script.on_nth_tick",
    "remote.add_interface",
)


class GitError(Exception):
    """A git command failed while building the digest."""


def git(args, allowed=(0,)):
    try:
        result = subprocess.run(
            ["git", *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False
        )
    except OSError as error:
        raise GitError(str(error)) from error
    if result.returncode not in allowed:
        message = result.stderr.decode("utf-8", errors="replace").strip()
        if not message:
            message = "git %s exited with status %d" % (" ".join(args), result.returncode)
        raise GitError(message)
    return result.stdout, result.returncode


def changed_files(base, head):
    output, _ = git(["diff", "--no-renames", "--name-status", "-z", "%s...%s" % (base, head)])
    fields = output.split(b"\0")
    changes = []
    index = 0
    while index + 1 < len(fields):
        status = fields[index].decode("ascii", errors="replace")
        path = fields[index + 1].decode("utf-8", errors="surrogateescape")
        if status and path:
            changes.append((status[0], path))
        index += 2
    return changes


def file_diff(base, head, path):
    output, _ = git([
        "--literal-pathspecs", "diff", "--no-renames", "--unified=0", "--no-ext-diff",
        "--no-color", "%s...%s" % (base, head), "--", path,
    ])
    changes = []
    in_hunk = False
    for line in output.decode("utf-8", errors="replace").splitlines():
        if line.startswith("@@"):
            in_hunk = True
        elif in_hunk and line.startswith("+"):
            changes.append(("+", line[1:]))
        elif in_hunk and line.startswith("-"):
            changes.append(("-", line[1:]))
    return changes


def info_at(ref):
    output, _ = git(["show", "%s:info.json" % ref])
    return json.loads(output.decode("utf-8"))


def parse_dependency(value):
    match = DEPENDENCY.fullmatch(value)
    if not match:
        return ("", value.strip(), "", "")
    prefix, name, operator, version = match.groups()
    return (prefix or "", name.strip(), operator or "", version or "")


def format_dependency(dependency):
    prefix, name, operator, version = dependency
    condition = (" %s %s" % (operator, version)) if operator and version else ""
    prefix_text = (prefix + " ") if prefix else ""
    return "%s%s%s" % (prefix_text, name, condition)


def dependency_lines(base, head, merge_base):
    try:
        old_info = info_at(merge_base)
        new_info = info_at(head)
        if not isinstance(old_info, dict) or not isinstance(new_info, dict):
            raise ValueError("info.json must contain an object")
    except (UnicodeDecodeError, json.JSONDecodeError, ValueError) as error:
        return ["- could not parse info.json: %s" % error]

    old_dependencies = old_info.get("dependencies", [])
    new_dependencies = new_info.get("dependencies", [])
    if not isinstance(old_dependencies, list):
        old_dependencies = []
    if not isinstance(new_dependencies, list):
        new_dependencies = []
    old = collections.Counter(parse_dependency(item) for item in old_dependencies if isinstance(item, str))
    new = collections.Counter(parse_dependency(item) for item in new_dependencies if isinstance(item, str))

    old_by_name = collections.defaultdict(collections.Counter)
    new_by_name = collections.defaultdict(collections.Counter)
    for dependency, count in old.items():
        old_by_name[dependency[1]][dependency] = count
    for dependency, count in new.items():
        new_by_name[dependency[1]][dependency] = count

    changed = []
    added = []
    removed = []
    for name in sorted(set(old_by_name) | set(new_by_name)):
        old_mod = old_by_name[name]
        new_mod = new_by_name[name]
        if len(old_mod) == len(new_mod) == 1 and old_mod != new_mod:
            old_dependency = next(iter(old_mod))
            new_dependency = next(iter(new_mod))
            changed.append("- changed: `%s` → `%s`" % (
                format_dependency(old_dependency), format_dependency(new_dependency)
            ))
            continue
        removed.extend(
            "- removed: `%s`" % format_dependency(dependency)
            for dependency in sorted(old_mod - new_mod)
        )
        added.extend(
            "- added: `%s`" % format_dependency(dependency)
            for dependency in sorted(new_mod - old_mod)
        )

    lines = changed + added + removed

    old_factorio = old_info.get("factorio_version")
    new_factorio = new_info.get("factorio_version")
    if old_factorio != new_factorio:
        old_value = "none" if old_factorio is None else str(old_factorio)
        new_value = "none" if new_factorio is None else str(new_factorio)
        lines.append("- changed: Factorio version `%s` → `%s`" % (old_value, new_value))
    return lines


def is_settings_file(path):
    return path in ("settings.lua", "settings-updates.lua", "settings-final-fixes.lua") or path.startswith("settings/")


def setting_lines(base, head, changes):
    lines = []
    for _, path in sorted(changes):
        if not is_settings_file(path):
            continue
        changed = file_diff(base, head, path)
        added_names = []
        removed_names = []
        added_defaults = []
        removed_defaults = []
        for sign, line in changed:
            for name in SETTING_NAME.finditer(line):
                (added_names if sign == "+" else removed_names).append(name.group(1))
            if DEFAULT_VALUE.search(line):
                (added_defaults if sign == "+" else removed_defaults).append(line.strip())
        removed_name_counts = collections.Counter(removed_names)
        added_name_counts = collections.Counter(added_names)
        unchanged_names = removed_name_counts & added_name_counts
        removed_names = list((removed_name_counts - unchanged_names).elements())
        added_names = list((added_name_counts - unchanged_names).elements())
        removed_default_counts = collections.Counter(removed_defaults)
        added_default_counts = collections.Counter(added_defaults)
        unchanged_defaults = removed_default_counts & added_default_counts
        removed_defaults = list((removed_default_counts - unchanged_defaults).elements())
        added_defaults = list((added_default_counts - unchanged_defaults).elements())
        lines.append("- `%s`" % path)
        lines.extend("  - added setting `%s`" % name for name in sorted(added_names))
        lines.extend("  - removed setting `%s`" % name for name in sorted(removed_names))
        lines.extend("  - was `%s`" % value for value in sorted(removed_defaults))
        lines.extend("  - now `%s`" % value for value in sorted(added_defaults))
    return lines


def storage_field_exists(merge_base, field):
    pattern = (
        "(^|[^[:alnum:]_])storage[[:space:]]*[.][[:space:]]*%s([^[:alnum:]_]|$)" % field
    )
    _, status = git([
        "--literal-pathspecs", "grep", "-I", "-E", "-q", "-e", pattern, merge_base, "--"
    ], allowed=(0, 1))
    return status == 0


def has_configuration_changed(head, changes):
    paths = [path for status, path in changes if status != "D" and is_runtime_lua(path)]
    if not paths:
        return False
    _, status = git([
        "--literal-pathspecs", "grep", "-I", "-F", "-q", "-e", "on_configuration_changed",
        head, "--", *paths,
    ], allowed=(0, 1))
    return status == 0


def is_removed_lua(path, status):
    if status != "D" or not path.endswith(".lua"):
        return False
    return path.startswith(("prototypes/", "scripts/")) or "/" not in path


def is_runtime_lua(path):
    return path.endswith(".lua") and not path.startswith(("tests/", "tools/"))


def render_section(title, lines):
    if not lines:
        return ""
    return "### %s\n\n%s" % (title, "\n".join(lines))


def build_digest(base, head):
    git(["rev-parse", "--show-toplevel"])
    output, _ = git(["merge-base", base, head])
    merge_base = output.decode("ascii").strip()
    changes = changed_files(base, head)
    sections = []

    dependencies = dependency_lines(base, head, merge_base)
    if dependencies:
        sections.append(render_section("Dependencies", dependencies))

    settings = setting_lines(base, head, changes)
    if settings:
        sections.append(render_section("Startup settings", settings))

    migrations = [
        "- `%s`" % path for status, path in sorted(changes)
        if status in ("A", "M", "T") and path.startswith("migrations/")
    ]
    if migrations:
        sections.append(render_section("Migrations", migrations))

    lua_diffs = {
        path: file_diff(base, head, path)
        for _, path in changes if is_runtime_lua(path)
    }
    event_files = [
        "- `%s`" % path for path, lines in sorted(lua_diffs.items())
        if any(any(token in text for token in EVENT_HANDLERS) for _, text in lines)
    ]
    if event_files:
        sections.append(render_section("Event handlers", event_files))

    removed = [
        "- `%s`" % path for status, path in sorted(changes)
        if is_removed_lua(path, status)
    ]
    if removed:
        sections.append(render_section("Removed files", removed))

    storage_files_changed = any(path.endswith("types/storage.lua") for _, path in changes)
    new_storage_fields = {
        match.group(1)
        for path, lines in lua_diffs.items()
        for sign, text in lines if sign == "+"
        for match in STORAGE_ASSIGNMENT.finditer(text)
    }
    storage_changed = storage_files_changed or any(
        not storage_field_exists(merge_base, field) for field in sorted(new_storage_fields)
    )
    migrations_changed = any(
        status in ("A", "M", "T") and path.startswith("migrations/")
        for status, path in changes
    )
    if storage_changed and not migrations_changed and not has_configuration_changed(head, changes):
        sections.append(render_section(
            "Storage", ["⚠ storage changed without a migration or on_configuration_changed"]
        ))

    sections = [section for section in sections if section]
    if not sections:
        return "No change a running save would notice.\n"
    return "\n\n".join(sections) + "\n"


def main(argv):
    if len(argv) != 3:
        print("usage: digest.py <base sha> <head sha>", file=sys.stderr)
        return 0
    try:
        sys.stdout.write(build_digest(argv[1], argv[2]))
    except GitError as error:
        print(str(error), file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
