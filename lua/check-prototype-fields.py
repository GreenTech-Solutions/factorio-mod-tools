#!/usr/bin/env python3
"""Check top-level fields in Factorio prototype table constructors.

When updating Factorio, review the game's changelog for Removed, Moved and
Replaced entries naming Prototype::field, then verify every field against the
matching prototype-api class in the emmylua library. Add or update entries in
REMOVED_FIELDS below. Do not add fields of nested prototype types or MapSettings.
"""

from __future__ import annotations

import difflib
import json
import re
import sys
from dataclasses import dataclass
from pathlib import Path


# (replacement, version). The class and field come from each key below.
REMOVED_FIELDS = {
    "LoaderPrototype": {
        "circuit_connector_layer": ("CircuitConnectorSprites::render_layer", "2.1.15"),
    },
    "ItemPrototype": {
        "fuel_category": ("fuel_categories", "2.1.20"),
    },
    "AssemblingMachinePrototype": {
        "enable_logistic_control_behavior": ('EntityPrototypeFlag "no-logistic-connection"', "2.1.7"),
    },
    "AsteroidPrototype": {"mass": ("damage_per_hp", "2.1.7")},
    "CargoLandingPadPrototype": {
        "robot_animation": ("robot_door", "2.1.7"),
        "robot_landing_location_offset": ("robot_door", "2.1.7"),
        "robot_opened_duration": ("robot_door", "2.1.7"),
        "robot_animation_sound": ("robot_door", "2.1.7"),
    },
    "LogisticContainerPrototype": {
        "animation": ("robot_door", "2.1.7"),
        "landing_location_offset": ("robot_door", "2.1.7"),
        "opened_duration": ("robot_door", "2.1.7"),
        "animation_sound": ("robot_door", "2.1.7"),
    },
    "CraftingMachinePrototype": {"forced_symmetry": ("use_mirroring", "2.1.7")},
    "DeconstructionItemPrototype": {
        "tile_filter_count": ("dynamic filter counts", "2.1.7"),
        "entity_filter_count": ("dynamic filter counts", "2.1.7"),
    },
    "EntityPrototype": {"build_base_evolution_requirement": (None, "2.1.7")},
    "GeneratorPrototype": {
        "horizontal_animation": ("pictures", "2.1.7"),
        "vertical_animation": ("pictures", "2.1.7"),
        "horizontal_frozen_patch": ("pictures", "2.1.7"),
        "vertical_frozen_patch": ("pictures", "2.1.7"),
    },
    "MiningDrillPrototype": {
        "base_picture": ("working_visualisations", "2.1.7"),
        "base_render_layer": ("working_visualisations", "2.1.7"),
    },
    "PumpPrototype": {
        "fluid_wagon_connector_alignment_tolerance": (None, "2.1.7"),
        "fluid_wagon_connector_graphics": ("wagon_connection_graphics", "2.1.7"),
    },
    "RecipePrototype": {
        "category": ("categories", "2.1.7"),
        "additional_categories": ("categories", "2.1.7"),
        "always_show_products": (None, "2.1.7"),
        "show_amount_in_title": (None, "2.1.7"),
        "result_is_always_fresh": ("ItemProductPrototype::always_fresh", "2.1.7"),
        "reset_freshness_on_craft": ("ItemProductPrototype::reset_freshness_on_craft", "2.1.7"),
    },
    "SpacePlatformHubPrototype": {"dump_container": (None, "2.1.7")},
    "VehiclePrototype": {
        "braking_power": ("braking_force", "2.1.7"),
        "friction": ("friction_force", "2.1.7"),
    },
}


LONG_OPEN_RE = re.compile(r"\[(=*)\[")
ID_RE = re.compile(r"[A-Za-z_][A-Za-z_0-9]*")
DEC_ESCAPE_RE = re.compile(r"[0-9]{1,3}")


@dataclass(frozen=True)
class Token:
    kind: str
    value: str
    line: int


def tokenize(source: str) -> list[Token]:
    tokens: list[Token] = []
    i = 0
    line = 1
    n = len(source)

    def newline(at: int) -> int:
        nonlocal line
        if source[at] == "\r" and at + 1 < n and source[at + 1] == "\n":
            line += 1
            return at + 2
        line += 1
        return at + 1

    def long_open(at: int) -> tuple[int, str] | None:
        if at >= n or source[at] != "[":
            return None
        match = LONG_OPEN_RE.match(source, at)
        return (len(match.group(0)), "]" + match.group(1) + "]") if match else None

    while i < n:
        ch = source[i]
        if ch in " \t\v\f":
            i += 1
            continue
        if ch in "\r\n":
            i = newline(i)
            continue
        if source.startswith("--", i):
            start = i + 2
            opening = long_open(start)
            if opening:
                width, closing = opening
                end = source.find(closing, start + width)
                end = n if end < 0 else end + len(closing)
                while i < end:
                    if source[i] in "\r\n":
                        i = newline(i)
                    else:
                        i += 1
            else:
                while i < n and source[i] not in "\r\n":
                    i += 1
            continue
        opening = long_open(i)
        if opening:
            start_line = line
            width, closing = opening
            body_start = i + width
            closing_at = source.find(closing, body_start)
            end = n if closing_at < 0 else closing_at + len(closing)
            value = source[body_start:closing_at if closing_at >= 0 else n]
            if value.startswith("\r\n"):
                value = value[2:]
            elif value.startswith(("\r", "\n")):
                value = value[1:]
            while i < end:
                if source[i] in "\r\n":
                    i = newline(i)
                else:
                    i += 1
            tokens.append(Token("string", value.replace("\r\n", "\n").replace("\r", "\n"), start_line))
            continue
        if ch in "'\"":
            quote = ch
            start_line = line
            i += 1
            value: list[str] = []
            while i < n and source[i] != quote:
                if source[i] == "\\" and i + 1 < n:
                    nxt = source[i + 1]
                    if nxt in "\r\n":
                        i = newline(i + 1)
                    else:
                        if nxt == "z":
                            i += 2
                            while i < n and source[i] in " \t\v\f\r\n":
                                if source[i] in "\r\n":
                                    i = newline(i)
                                else:
                                    i += 1
                            continue
                        if "0" <= nxt <= "9":
                            m = DEC_ESCAPE_RE.match(source, i + 1)
                            assert m
                            i = m.end()
                            continue
                        value.append({"n": "\n", "r": "\r", "t": "\t", "\\": "\\", "'": "'", '"': '"'}.get(nxt, nxt))
                        i += 2
                else:
                    if source[i] in "\r\n":
                        i = newline(i)
                        value.append("\n")
                    else:
                        value.append(source[i])
                        i += 1
            if i < n:
                i += 1
            tokens.append(Token("string", "".join(value), start_line))
            continue
        if ("A" <= ch <= "Z") or ("a" <= ch <= "z") or ch == "_":
            m = ID_RE.match(source, i)
            assert m
            tokens.append(Token("id", m.group(0), line))
            i = m.end()
            continue
        if source[i : i + 2] in {"==", "~=", "<=", ">="}:
            tokens.append(Token("symbol", source[i : i + 2], line))
            i += 2
            continue
        tokens.append(Token("symbol", ch, line))
        i += 1
    return tokens


def parse_api(library: Path) -> tuple[dict[str, str], dict[str, str | None], dict[str, set[str]]]:
    api = library / "prototype-api"
    data_path = api / "data.lua"
    type_map: dict[str, str] = {}
    if data_path.is_file():
        data = data_path.read_text(encoding="utf-8", errors="replace")
        for line in data.splitlines():
            match = re.search(r'---@field\s+\["([^"]+)"\]\s+table\s*<\s*string\s*,\s*([A-Za-z_][A-Za-z_0-9]*)\s*>', line)
            if match:
                type_map[match.group(1)] = match.group(2)

    parents: dict[str, str | None] = {}
    fields: dict[str, set[str]] = {}
    class_re = re.compile(r"^---@class(?:\s+\(exact\))?\s+([A-Za-z_][A-Za-z_0-9]*)(?::([A-Za-z_][A-Za-z_0-9]*))?")
    field_re = re.compile(r'^---@field\s+(?:\["([^"\]]+)"\]|([A-Za-z_][A-Za-z_0-9-]*))')
    for path in (api / "prototypes").glob("*.lua"):
        current: str | None = None
        for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
            match = class_re.match(line)
            if match:
                current = match.group(1)
                parents[current] = match.group(2)
                fields.setdefault(current, set())
                continue
            match = field_re.match(line)
            if match and current:
                fields[current].add(match.group(1) or match.group(2))
    return type_map, parents, fields


def class_fields(class_name: str, parents: dict[str, str | None], fields: dict[str, set[str]]) -> set[str]:
    result: set[str] = set()
    seen: set[str] = set()
    current: str | None = class_name
    while current and current not in seen:
        seen.add(current)
        result.update(fields.get(current, set()))
        current = parents.get(current)
    return result


def block_end(tokens: list[Token], start: int) -> int:
    """Index after a function expression's matching end."""
    stack = ["function"]
    i = start + 1
    while i < len(tokens) and stack:
        token = tokens[i]
        if token.kind == "id":
            if token.value == "function":
                stack.append("function")
            elif token.value == "if":
                stack.append("if")
            elif token.value in {"for", "while"}:
                stack.append("loop_header")
            elif token.value == "do":
                if stack[-1] == "loop_header":
                    stack[-1] = "loop"
                else:
                    stack.append("do")
            elif token.value == "repeat":
                stack.append("repeat")
            elif token.value == "until" and stack[-1] == "repeat":
                stack.pop()
            elif token.value == "end" and stack[-1] != "repeat":
                stack.pop()
        i += 1
    return i


def string_literal_value(tokens: list[Token], value_index: int) -> str | None:
    if value_index >= len(tokens) or tokens[value_index].kind != "string":
        return None
    after = tokens[value_index + 1] if value_index + 1 < len(tokens) else None
    if after and after.kind == "symbol" and after.value in {",", ";", "}"}:
        return tokens[value_index].value
    return None


def table_info(tokens: list[Token], start: int) -> tuple[dict[str, tuple[str | None, int]], int]:
    keys: dict[str, tuple[str | None, int]] = {}
    depth = 1
    paren_depth = 0
    bracket_depth = 0
    at_field_start = True
    i = start + 1
    while i < len(tokens) and depth:
        token = tokens[i]
        if token.kind == "id" and token.value == "function":
            at_field_start = False
            i = block_end(tokens, i)
            continue
        if token.kind == "symbol" and token.value == "{":
            depth += 1
            at_field_start = False
            i += 1
            continue
        if token.kind == "symbol" and token.value == "}":
            depth -= 1
            at_field_start = False
            i += 1
            continue
        if depth == 1:
            if token.kind == "symbol" and token.value == "(":
                paren_depth += 1
                at_field_start = False
                i += 1
                continue
            if token.kind == "symbol" and token.value == ")":
                if paren_depth > 0:
                    paren_depth -= 1
                at_field_start = False
                i += 1
                continue
            if token.kind == "symbol" and token.value in {",", ";"}:
                at_field_start = paren_depth == 0 and bracket_depth == 0
                i += 1
                continue
            if paren_depth == 0 and bracket_depth == 0 and at_field_start:
                if (
                    token.kind == "id"
                    and i + 1 < len(tokens)
                    and tokens[i + 1].kind == "symbol"
                    and tokens[i + 1].value == "="
                ):
                    key, line, value_index = token.value, token.line, i + 2
                    keys[key] = (string_literal_value(tokens, value_index), line)
                    at_field_start = False
                    i = value_index
                    continue
                if (
                    token.kind == "symbol"
                    and token.value == "["
                    and i + 3 < len(tokens)
                    and tokens[i + 1].kind == "string"
                    and tokens[i + 2].kind == "symbol"
                    and tokens[i + 2].value == "]"
                    and tokens[i + 3].kind == "symbol"
                    and tokens[i + 3].value == "="
                ):
                    key, line, value_index = tokens[i + 1].value, token.line, i + 4
                    keys[key] = (string_literal_value(tokens, value_index), line)
                    at_field_start = False
                    i = value_index
                    continue
            if token.kind == "symbol" and token.value == "[":
                bracket_depth += 1
            elif token.kind == "symbol" and token.value == "]" and bracket_depth > 0:
                bracket_depth -= 1
            at_field_start = False
        i += 1
    return keys, i


def should_skip(path: Path, root: Path) -> bool:
    parts = path.relative_to(root).parts
    excluded = {"tests", "test", "spec", "tools", "examples"}
    return any(part.startswith(".") or part == "node_modules" for part in parts) or bool(parts and parts[0] in excluded)


def main() -> int:
    if len(sys.argv) != 3:
        print("usage: check-prototype-fields.py <mod> <library>", file=sys.stderr)
        return 2
    root, library = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    try:
        info = json.loads((root / "info.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        info = {}
    version = info.get("factorio_version") if isinstance(info, dict) else None
    if version and tuple(str(version).split(".")[:2]) != ("2", "1"):
        print(f"prototype fields: skipped (factorio_version {version}, requires 2.1)")
        return 0

    type_map, parents, fields = parse_api(library)
    if not type_map or not fields:
        print("error: prototype API library has no prototype type mapping or classes", file=sys.stderr)
        return 2

    tables = errors = warnings = 0
    for path in sorted(root.rglob("*.lua")):
        if should_skip(path, root):
            continue
        source = path.read_bytes().decode("utf-8", errors="replace")
        tokens = tokenize(source)
        for i, token in enumerate(tokens):
            if token.kind != "symbol" or token.value != "{":
                continue
            info_table, _ = table_info(tokens, i)
            type_value = info_table.get("type", (None, 0))[0]
            if not type_value or "name" not in info_table or type_value not in type_map:
                continue
            class_name = type_map[type_value]
            known = class_fields(class_name, parents, fields)
            if not known:
                continue
            if {"amount", "amount_min", "amount_max"} & info_table.keys():
                continue
            tables += 1
            removed_by_class: dict[str, tuple[str | None, str]] = {}
            seen: set[str] = set()
            current: str | None = class_name
            while current and current not in seen:
                seen.add(current)
                for field, (replacement, removed_version) in REMOVED_FIELDS.get(current, {}).items():
                    removed_by_class.setdefault(field, (replacement, removed_version))
                current = parents.get(current)
            relative = path.relative_to(root).as_posix()
            for key, (_, line) in info_table.items():
                if key in {"type", "name"} or key in known:
                    continue
                if key in removed_by_class:
                    replacement, removed_version = removed_by_class[key]
                    message = f"{class_name}::{key} was removed in {removed_version}"
                    if replacement:
                        message += f", use {replacement}"
                    print(f"{relative}:{line}: error: {message}")
                    errors += 1
                else:
                    close = difflib.get_close_matches(key, sorted(known), n=1, cutoff=0.86)
                    if close:
                        print(f"{relative}:{line}: warning: {class_name} has no field {key}, did you mean {close[0]}?")
                        warnings += 1
    print(f"prototype fields: {tables} tables, {errors} error(s), {warnings} warning(s)")
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
