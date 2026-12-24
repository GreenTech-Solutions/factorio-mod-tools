#!/usr/bin/env python3
"""Check Russian locale entries against English in a Factorio mod.

  lua/check-locale.py [mod directory]    default: the current directory

Missing or extra substitutions, missing tags and a missing trailing space after an English colon are errors.
Keys present in only one locale are warnings because a mod may translate another mod's texts.
Reads UTF-8 CFG files in alphabetical order, accepts a leading BOM, and keeps the last repeated key.
Plural wrappers are ignored while their contents are checked as text. Repeated placeholders and tags count once.
"""
import re
import sys
from pathlib import Path

FIXED = (
    "__CONTROL_STYLE_BEGIN__", "__CONTROL_STYLE_END__", "__REMARK_COLOR_BEGIN__", "__REMARK_COLOR_END__",
    "__CONTROL_LEFT_CLICK__", "__CONTROL_RIGHT_CLICK__", "__CONTROL_MOVE__", "__CONTROL_KEY_CTRL__",
    "__CONTROL_KEY_SHIFT__",
)
PLACEHOLDER = re.compile(
    "|".join(re.escape(item) for item in FIXED)
    + r"|__\d+__|__ALT_CONTROL__\d+__[A-Za-z0-9._-]+?__|__[A-Z]+(?:_[A-Z]+)*__[A-Za-z0-9._-]+?__"
)
PLURAL_OPEN = re.compile(r"__plural_for_parameter__\d+__\{")
TAG = re.compile(r"\[([a-z][a-z-]*=[^\]]*|/color|/font|\.color|\.font)\]")


def parse_file(path: Path):
    """Return the last value for each section/key, with its source location."""
    result = {}
    section = ""
    text = path.read_bytes().decode("utf-8-sig")
    for number, line in enumerate(text.split("\n"), 1):
        if line.endswith("\r"):
            line = line[:-1]
        if not line.strip() or line.startswith((";", "#")):
            continue
        section_line = line.strip()
        if section_line.startswith("[") and section_line.endswith("]"):
            section = section_line[1:-1]
            continue
        if "=" not in line:
            continue
        key, value = line.split("=", 1)
        result[(section, key)] = (value, path, number)
    return result


def placeholders(value: str) -> set:
    value = PLURAL_OPEN.sub("", value)
    return set(PLACEHOLDER.findall(value))


def tags(value: str) -> set:
    result = set()
    for match in TAG.finditer(value):
        body = match.group(1)
        if body in ("/color", "/font", ".color", ".font"):
            result.add(f"[{body}]")
        elif "=" in body:
            name, tag_value = body.split("=", 1)
            if name == "tooltip":
                tag_value = tag_value.rsplit(",", 1)[-1].strip()
            result.add(f"[{name}={tag_value}]")
    return result


def read_locale(mod: Path, language: str, errors: list) -> dict:
    entries = {}
    directory = mod / "locale" / language
    for path in sorted(directory.glob("*.cfg"), key=lambda item: item.name):
        try:
            parsed = parse_file(path)
        except UnicodeDecodeError:
            errors.append((path.relative_to(mod).as_posix(), 0, f"{path.relative_to(mod).as_posix()}: error: not UTF-8"))
            continue
        entries.update(parsed)
    return entries


def check(mod: Path):
    errors = []
    en_dir = mod / "locale" / "en"
    ru_dir = mod / "locale" / "ru"
    if not en_dir.is_dir():
        return None
    if not ru_dir.is_dir():
        return None

    english = read_locale(mod, "en", errors)
    russian = read_locale(mod, "ru", errors)
    for identity in english.keys() & russian.keys():
        en_value, _, _ = english[identity]
        ru_value, ru_path, ru_line = russian[identity]
        label = f"[{identity[0]}] {identity[1]}"
        en_substitutions = placeholders(en_value)
        ru_substitutions = placeholders(ru_value)
        for item in sorted(en_substitutions - ru_substitutions):
            errors.append((ru_path.relative_to(mod).as_posix(), ru_line,
                           f"{ru_path.relative_to(mod).as_posix()}:{ru_line}: error: {label}: {item} is missing"))
        for item in sorted(ru_substitutions - en_substitutions):
            errors.append((ru_path.relative_to(mod).as_posix(), ru_line,
                           f"{ru_path.relative_to(mod).as_posix()}:{ru_line}: error: {label}: {item} is not in the English text"))
        for item in sorted(tags(en_value) - tags(ru_value)):
            errors.append((ru_path.relative_to(mod).as_posix(), ru_line,
                           f"{ru_path.relative_to(mod).as_posix()}:{ru_line}: error: {label}: {item} is missing"))
        if en_value.endswith(": ") and not ru_value.endswith(" "):
            errors.append((ru_path.relative_to(mod).as_posix(), ru_line,
                           f"{ru_path.relative_to(mod).as_posix()}:{ru_line}: error: {label}: the space after the colon is missing"))

    errors.sort(key=lambda item: (item[0], item[1], item[2]))
    return errors, english, russian


def warning_lines(entries: dict, other: dict, mod: Path, message: str) -> list:
    rows = []
    for identity, (_, path, line) in entries.items():
        if identity in other:
            continue
        section, key = identity
        rows.append((path.relative_to(mod).as_posix(), line,
                     f"{path.relative_to(mod).as_posix()}:{line}: warning: [{section}] {key} {message}"))
    return [row[2] for row in sorted(rows, key=lambda item: (item[0], item[1], item[2]))]


def main() -> int:
    mod = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    result = check(mod)
    if result is None:
        locale = mod / "locale"
        missing = "en" if not (locale / "en").is_dir() else "ru"
        print(f"locale: no locale/{missing}, skipped")
        return 0
    errors, english, russian = result
    for _, _, message in errors:
        print(message)
    missing = warning_lines(english, russian, mod, "has no Russian text")
    extra = warning_lines(russian, english, mod, "is not in locale/en")
    for lines, suffix in ((missing, "without Russian text"), (extra, "not in locale/en")):
        for line in lines[:10]:
            print(line)
        if len(lines) > 10:
            print(f"... and {len(lines) - 10} more keys {suffix}")
    error_count = len(errors)
    warning_count = len(missing) + len(extra)
    print(f"locale: {len(english)} English keys, {len(russian)} Russian, {error_count} error(s), {warning_count} warning(s)")
    return 1 if error_count else 0


if __name__ == "__main__":
    sys.exit(main())
