#!/usr/bin/env python3
"""Warn about control-stage storage access that happens outside event handlers.

This reads Lua 5.2 bytecode listings rather than searching source text, so local
variables named ``storage`` do not count as the global. The on_load analysis
tracks storage-derived registers through forward branches. Backward jumps are
not followed, so loops are analyzed once. It does not detect named on_load
handlers, writes from nested functions, table.insert(storage.x, ...), or
conditional event registrations; those cases still need review. It also misses
on_load when ``function`` starts on the next line and writes through values
obtained by iterating storage, such as ``for _, v in pairs(storage.items)``.
"""

from __future__ import annotations

import os
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path


EXCLUDED_DIRS = {
    ".git",
    "examples",
    "migrations",
    "node_modules",
    "spec",
    "test",
    "tests",
    "tools",
}

HEADER_RE = re.compile(r"^(main|function) <.*:(\d+),(\d+)> \(")
INSTRUCTION_RE = re.compile(
    r"^\s*(\d+)\s+\[(\d+)\]\s+([A-Z][A-Z0-9]*)\s*(.*?)\s*$"
)
ON_LOAD_RE = re.compile(r"^\s*script\.on_load\s*\(\s*function\b")


@dataclass
class Instruction:
    pc: int
    line: int
    op: str
    args: list[str]
    comment: str


@dataclass
class Block:
    kind: str
    start_line: int
    instructions: list[Instruction]


def parse_listing(text: str) -> list[Block]:
    blocks: list[Block] = []
    current: Block | None = None
    for raw in text.splitlines():
        header = HEADER_RE.match(raw)
        if header:
            current = Block(header.group(1), int(header.group(2)), [])
            blocks.append(current)
            continue
        if current is None:
            continue
        match = INSTRUCTION_RE.match(raw)
        if not match:
            continue
        pc, line, op, rest = match.groups()
        operands, separator, comment = rest.partition(";")
        current.instructions.append(
            Instruction(int(pc), int(line), op, operands.split(), comment.strip() if separator else "")
        )
    return blocks


def register(value: str) -> int | None:
    try:
        return int(value)
    except (TypeError, ValueError):
        return None


def comment_names_global(instruction: Instruction, name: str) -> bool:
    return f'_ENV "{name}"' in instruction.comment


def top_level_findings(block: Block) -> list[tuple[int, str]]:
    findings: list[tuple[int, str]] = []
    settings_registers: set[int] = set()
    for instruction in block.instructions:
        op, args = instruction.op, instruction.args
        if op in {"GETTABUP", "SETTABUP"} and comment_names_global(instruction, "storage"):
            findings.append(
                (instruction.line, "storage is read or written at file top level; access it from an event handler")
            )

        if op == "GETTABUP" and len(args) >= 1 and comment_names_global(instruction, "settings"):
            dest = register(args[0])
            if dest is not None:
                settings_registers.add(dest)
            continue

        if op == "GETTABLE" and len(args) >= 3:
            dest, table = register(args[0]), register(args[1])
            is_global = '"global"' in instruction.comment
            if table in settings_registers and is_global:
                findings.append(
                    (instruction.line, "settings.global is read at file top level; access it from an event handler")
                )
                if dest is not None:
                    settings_registers.add(dest)
                continue
            if dest is not None:
                settings_registers.discard(dest)
            continue

        # Instructions with a register destination invalidate any previous
        # settings value in that register. This is only needed for the direct
        # settings.global chain above; unrelated registers remain untouched.
        dest = destination_register(op, args)
        if dest is not None:
            settings_registers.discard(dest)
        if op in {"CALL", "TAILCALL"} and args:
            first = register(args[0])
            if first is not None:
                settings_registers = {r for r in settings_registers if r < first}
    return findings


def destination_register(op: str, args: list[str]) -> int | None:
    if not args:
        return None
    if op in {
        "MOVE", "LOADK", "LOADKX", "LOADBOOL", "LOADNIL", "GETUPVAL", "GETTABUP",
        "GETTABLE", "NEWTABLE", "SELF", "ADD", "SUB", "MUL", "MOD", "POW", "DIV",
        "IDIV", "BAND", "BOR", "BXOR", "SHL", "SHR", "UNM", "BNOT", "NOT", "LEN",
        "CONCAT", "CLOSURE", "TESTSET", "FORLOOP", "FORPREP", "TFORLOOP",
    }:
        return register(args[0])
    if op in {"CALL", "TAILCALL"}:
        return register(args[0])
    return None


def written_registers(instruction: Instruction) -> tuple[int | None, bool]:
    """Return a single destination and whether the instruction clobbers upward."""
    op, args = instruction.op, instruction.args
    first = register(args[0]) if args else None
    if op == "LOADNIL" and len(args) >= 2 and first is not None:
        count = register(args[1])
        return (first + count, False) if count is not None else (first, False)
    if op == "SELF" and first is not None:
        return first + 1, False
    if op == "CALL" and first is not None:
        # C == 0 means a variable number of results; all registers from A up
        # may be replaced. Otherwise C - 1 results occupy A through A+C-2.
        result_count = register(args[2]) if len(args) >= 3 else None
        if result_count == 0:
            return first, True
        return (first + max(0, result_count - 2), False) if result_count is not None else (first, True)
    if op == "VARARG" and first is not None:
        result_count = register(args[1]) if len(args) >= 2 else None
        if result_count == 0:
            return first, True
        return (first + max(0, result_count - 2), False) if result_count is not None else (first, True)
    if op == "TFORCALL" and first is not None and len(args) >= 2:
        count = register(args[1])
        return (first + 2 + count, False) if count is not None else (first, True)
    if op == "FORLOOP" and first is not None:
        return first + 3, False
    if op in {"SETTABUP", "SETUPVAL", "SETTABLE", "JMP", "EQ", "LT", "LE", "TEST", "CALL", "TAILCALL", "RETURN", "SETLIST", "CLOSE", "EXTRAARG"}:
        return None, False
    return (first, False) if destination_register(op, args) is not None else (None, False)


def on_load_writes(block: Block) -> list[int]:
    instructions = block.instructions
    if not instructions:
        return []
    # Each program counter receives the union of registers tagged on every
    # forward path reaching it. Backward jump edges are deliberately ignored.
    incoming: list[set[int] | None] = [None] * (len(instructions) + 1)
    incoming[0] = set()
    findings: list[int] = []

    for index, instruction in enumerate(instructions):
        state = incoming[index]
        if state is None:
            continue
        marks = set(state)
        op, args = instruction.op, instruction.args
        if op == "SETTABUP" and comment_names_global(instruction, "storage"):
            findings.append(instruction.line)
        elif op == "SETTABLE" and len(args) >= 3 and register(args[0]) in marks:
            findings.append(instruction.line)

        if op == "MOVE" and len(args) >= 2:
            dest, source = register(args[0]), register(args[1])
            if dest is not None:
                source_is_storage = source in marks
                marks.discard(dest)
                if source_is_storage:
                    marks.add(dest)
        elif op == "GETTABUP" and len(args) >= 1 and comment_names_global(instruction, "storage"):
            dest = register(args[0])
            if dest is not None:
                marks.add(dest)
        elif op == "GETTABLE" and len(args) >= 2:
            dest, table = register(args[0]), register(args[1])
            if dest is not None:
                table_is_storage = table in marks
                marks.discard(dest)
                if table_is_storage:
                    marks.add(dest)
        elif op == "CALL" and args:
            first = register(args[0])
            if first is not None:
                marks = {r for r in marks if r < first}
        else:
            last, clears_up = written_registers(instruction)
            if last is not None:
                first = register(args[0]) if args else None
                if first is not None:
                    if clears_up:
                        marks = {r for r in marks if r < first}
                    else:
                        marks.difference_update(range(first, last + 1))

        successors: list[int] = []
        if op == "JMP" and len(args) >= 2:
            offset = register(args[1])
            target = index + 1 + offset if offset is not None else -1
            if target > index and target <= len(instructions):
                successors.append(target)
            else:
                successors.append(index + 1)
        elif op in {"TEST", "TESTSET", "EQ", "LT", "LE"}:
            successors.extend((index + 1, min(index + 2, len(instructions))))
        else:
            successors.append(index + 1)

        for successor in successors:
            if successor > index:
                if incoming[successor] is None:
                    incoming[successor] = set(marks)
                else:
                    incoming[successor].update(marks)
    return findings


def lua_files(root: Path) -> list[Path]:
    result: list[Path] = []
    for current, dirs, files in os.walk(root, followlinks=False):
        dirs[:] = sorted(
            name for name in dirs
            if not name.startswith(".") and name not in EXCLUDED_DIRS
        )
        for name in sorted(files):
            path = Path(current) / name
            if name.endswith(".lua"):
                result.append(path)
    return sorted(result)


def main() -> int:
    root = Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    if len(sys.argv) > 2 or not root.is_dir():
        print(f"error: expected one mod directory, got {sys.argv[1:]}", file=sys.stderr)
        return 2
    toolchain = Path(os.environ.get("FACTORIO_LUA_HOME", Path.home() / ".local/share/factorio-lua"))
    luac = toolchain / "5.2/bin/luac"
    if not luac.is_file() or not os.access(luac, os.X_OK):
        print(f"error: Lua 5.2 luac not found or not executable: {luac}", file=sys.stderr)
        return 2

    findings: list[tuple[str, int, str]] = []
    try:
        for path in lua_files(root):
            result = subprocess.run(
                [str(luac), "-l", "-p", str(path)],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                check=False,
            )
            if result.returncode != 0:
                detail = result.stderr.strip() or result.stdout.strip() or "luac failed"
                print(f"error: could not parse {path.relative_to(root)}: {detail}", file=sys.stderr)
                return 2
            blocks = parse_listing(result.stdout)
            source_lines = path.read_text(encoding="utf-8", errors="replace").split("\n")
            relative = path.relative_to(root).as_posix()
            for block in blocks:
                if block.kind == "main":
                    findings.extend((relative, line, message) for line, message in top_level_findings(block))
                elif block.kind == "function" and 1 <= block.start_line <= len(source_lines):
                    if ON_LOAD_RE.match(source_lines[block.start_line - 1]):
                        findings.extend(
                            (relative, line, "storage is written in an on_load handler; on_load must not modify storage")
                            for line in on_load_writes(block)
                        )
    except (OSError, UnicodeError) as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    for path, line, message in findings:
        print(f"{path}:{line}: warning: {message}")
        if os.environ.get("GITHUB_ACTIONS") == "true":
            command_message = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
            command_path = path.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A").replace(":", "%3A")
            print(f"::warning file={command_path},line={line}::{command_message}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
