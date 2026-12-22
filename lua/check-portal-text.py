#!/usr/bin/env python3
"""Check the player-facing portal description and in-game description."""

import json
import html
import os
import re
import sys


VERSION = re.compile(r"\b\d+\.\d+\.\d+\b")
URL = re.compile(r"https?://[^\s<>]+")
ENTITY = re.compile(r"&(?:[A-Za-z][A-Za-z0-9]*|#[0-9]+|#x[0-9A-Fa-f]+);")
CYRILLIC = re.compile(r"[А-Яа-яЁё]", re.IGNORECASE)


def matching(text, start, opening, closing):
    depth = 0
    escaped = False
    for index in range(start, len(text)):
        char = text[index]
        if escaped:
            escaped = False
        elif char == "\\":
            escaped = True
        elif char == opening:
            depth += 1
        elif char == closing:
            depth -= 1
            if depth == 0:
                return index
    return None


def strip_link_destinations(line):
    # Keep link labels (including image alt text) and remove only balanced destinations.
    result = line
    while True:
        changed = False
        index = 0
        while index < len(result):
            if result[index] != "[" or (index and result[index - 1] == "\\"):
                index += 1
                continue
            label_end = matching(result, index, "[", "]")
            if label_end is None or label_end + 1 >= len(result) or result[label_end + 1] != "(":
                index += 1
                continue
            destination_end = matching(result, label_end + 1, "(", ")")
            if destination_end is None:
                index = label_end + 1
                continue
            result = result[:label_end + 1] + result[destination_end + 1:]
            changed = True
            break
        if not changed:
            return result


def strip_inline_code(line):
    out = []
    index = 0
    while index < len(line):
        if line[index] != "`":
            out.append(line[index])
            index += 1
            continue
        end_run = index
        while end_run < len(line) and line[end_run] == "`":
            end_run += 1
        fence = line[index:end_run]
        close = line.find(fence, end_run)
        if close < 0:
            out.append(fence)
            index = end_run
        else:
            index = close + len(fence)
    return "".join(out)


def check_lines(path, lines, markdown=False, coming_from_exception=True, line_map=None):
    errors = []
    fenced = False
    coming_from = False
    for number, raw in enumerate(lines, 1):
        shown_number = line_map[number - 1] if line_map else number
        stripped = raw.lstrip()
        if markdown and stripped.startswith("```"):
            fenced = not fenced
            continue
        if fenced:
            continue
        if markdown and stripped.startswith("## "):
            coming_from = stripped.startswith("## Coming from ")
        line = strip_inline_code(strip_link_destinations(raw)) if markdown else raw
        if markdown:
            line = URL.sub(lambda match: ";" if match.group(0).endswith(";") else "", line)
            line = ENTITY.sub("", line)
        if ";" in line:
            errors.append(f"{path}:{shown_number}: error: semicolon")
        if "—" in line and not CYRILLIC.search(line):
            errors.append(f"{path}:{shown_number}: error: English dash")
        if not (markdown and coming_from_exception and coming_from) and VERSION.search(line):
            errors.append(f"{path}:{shown_number}: error: version number")
    return errors


def check_description(path, markdown=False):
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().splitlines()
    except (OSError, UnicodeError) as exc:
        return [f"{path}:1: error: cannot read file: {exc}"]
    return check_lines(path, lines, markdown=markdown)


def main(argv=None):
    args = sys.argv[1:] if argv is None else argv
    mod = os.path.abspath(args[0] if args else ".")
    details_path = os.path.join(mod, "tools", "portal", "details.json")
    if not os.path.isfile(details_path):
        print("portal text: no tools/portal/details.json, skipped")
        return 0
    errors = check_description(os.path.join(mod, "tools", "portal", "description.md"), markdown=True)
    info_path = os.path.join(mod, "info.json")
    try:
        with open(info_path, encoding="utf-8") as handle:
            info = json.load(handle)
        if not isinstance(info, dict) or not isinstance(info.get("description"), str):
            raise ValueError("required field 'description' must be a string")
    except (OSError, UnicodeError, json.JSONDecodeError, ValueError) as exc:
        errors.append(f"{info_path}:1: error: {exc}")
    else:
        # Check the embedded string with the same line semantics as the Markdown file.
        description = info["description"]
        source_line = 1
        try:
            with open(info_path, encoding="utf-8") as handle:
                for number, source in enumerate(handle, 1):
                    if re.match(r'\s*"description"\s*:', source):
                        source_line = number
                        break
        except (OSError, UnicodeError):
            source_line = 1
        # Treat markdown code as code, but do not apply the Coming from version exception to this field.
        errors.extend(check_lines(info_path, description.splitlines(), markdown=True,
                                  coming_from_exception=False,
                                  line_map=[source_line] * len(description.splitlines())))
    for error in errors:
        print(error)
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
