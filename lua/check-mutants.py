#!/usr/bin/env python3
"""Mutate the changed lines of a mod's Lua modules and report a mutant that its tests do not catch.

A test that stays green when the code it covers is broken checks less than it seems to: it compares tables by
reference, takes the value the code sets as the value it started with, or checks a count with >= 1. Such a test is
found by breaking the code on purpose. This check makes one small change (a mutant) on each changed line and runs the
tests that load that module. A mutant all of them pass is a finding.

  lua/check-mutants.py [--base REF] [--strict] [--max-mutants 50] [--max-seconds 300] [mod directory]

Changed lines are the added lines of .lua files on top of the base (lua/git_diff.py: --base, else
$FACTORIO_MOD_CHECK_BASE, else the branch a pull request goes into, else origin/dev, else origin/HEAD), outside the
top-level tests/, test/ and spec/ folders. One mutant per line, the first of these that applies:
  - delete a one-line assignment (the line becomes empty)
  - == and ~= swap
  - <= becomes <, >= becomes >, < becomes <=, > becomes >=
  - the first number + 1
  - true and false swap
  - and and or swap
Comments, strings and lines that call log, error, assert or print are left alone. A mutant that does not compile is
counted as invalid, not as caught.

The tests of a module are the tests/lua/test_*.lua files that load it, directly or through other modules of the mod
(require("a.b") is a/b.lua or a/b/init.lua). Every test runs first without mutants: a test that fails then is left
out with a warning. The mutants run in a copy of the mod in a temporary folder, so the mod itself never changes. The
interpreter is $LUA, else Lua 5.2 of the check toolchain ($FACTORIO_LUA_HOME, default ~/.local/share/factorio-lua).
The tests run from the root of the copy with the caller's environment, as tests/run.sh runs them, so set LUA_INIT
and the like before the call. An environment value that starts with ../ or @../ is made absolute against the mod
folder, since the copy lives elsewhere. Each test run has 60 seconds, and a test that takes longer catches the mutant.

At most --max-mutants mutants and --max-seconds seconds per run, in file and line order. The rest is reported as not
checked. A surviving mutant prints file:line: warning: mutant survived: <mutant> (tests: …), with --strict error:
and exit 1. Without git, a base or tests/lua/test_*.lua the check is skipped with a note.
"""
import argparse
import glob
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from git_diff import added_lines, base_ref, git  # noqa: E402

SKIP_DIRS = ("tests", "test", "spec", "node_modules", ".git")
TEST_GLOB = "tests/lua/test_*.lua"
TEST_SECONDS = 60
NAME = r"[A-Za-z_]\w*"
TARGET = NAME + r"(?:\s*(?:\.\s*" + NAME + r"|\[[^\]]*\]))*"
ASSIGNMENT = re.compile(r"^\s*(?:local\s+)?" + TARGET + r"(?:\s*,\s*" + TARGET + r")*\s*=(?!=)")
SKIP_CALL = re.compile(r"\b(?:log|error|assert|print)\s*\(")
OPEN_END = re.compile(r"(?:[,({\[=+\-*/%^<>~.]|\b(?:and|or|not|then|do|else|function|return))\s*$")
REQUIRE = re.compile(r"\brequire\s*\(?\s*[\"']([^\"']+)[\"']")
NUMBER = re.compile(r"(?<![\w.])(\d+(?:\.\d+)?)(?![\w.])")
COMMENT_FILL = "\0"
STRING_FILL = "\1"


def checked(path):
    return path.endswith(".lua") and path.split("/")[0] not in SKIP_DIRS


def code_mask(text):
    """The text with comments replaced by COMMENT_FILL and strings by STRING_FILL, newlines kept."""
    out, i, n = [], 0, len(text)

    def long_bracket(at):
        match = re.match(r"\[(=*)\[", text[at:])
        return len(match.group(1)) if match else None

    def skip_long(at, level):
        close = "]" + "=" * level + "]"
        end = text.find(close, at)
        return n if end < 0 else end + len(close)

    while i < n:
        c = text[i]
        if text.startswith("--", i):
            level = long_bracket(i + 2)
            end = skip_long(i, level) if level is not None else text.find("\n", i)
            end = n if end < 0 else end
            out.append(re.sub(r"[^\n]", COMMENT_FILL, text[i:end]))
            i = end
        elif c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            j = min(j + 1, n)
            out.append(re.sub(r"[^\n]", STRING_FILL, text[i:j]))
            i = j
        elif c == "[" and long_bracket(i) is not None:
            end = skip_long(i, long_bracket(i))
            out.append(re.sub(r"[^\n]", STRING_FILL, text[i:end]))
            i = end
        else:
            out.append(c)
            i += 1
    return "".join(out)


def balanced(code):
    depth = 0
    for c in code:
        if c in "({[":
            depth += 1
        elif c in ")}]":
            depth -= 1
    return depth == 0


def short(text, limit=60):
    text = text.strip()
    return text if len(text) <= limit else text[:limit - 1] + "…"


def mutate(line, code):
    """(mutated line, description) for the first mutation that applies to the line, or None."""
    bare = code.replace(COMMENT_FILL, "").strip()
    if not bare or SKIP_CALL.search(code):
        return None
    if ASSIGNMENT.match(code) and balanced(code) and not OPEN_END.search(code.rstrip(COMMENT_FILL + " \t")):
        return "", f'delete "{short(line)}"'

    def at(match, new, description):
        return line[:match.start()] + new + line[match.end():], description

    match = re.search(r"==|~=", code)
    if match:
        new = "~=" if match.group() == "==" else "=="
        return at(match, new, f"{match.group()} -> {new}")
    match = re.search(r"<=|>=|<|>", code)
    if match:
        new = {"<=": "<", ">=": ">", "<": "<=", ">": ">="}[match.group()]
        return at(match, new, f"{match.group()} -> {new}")
    match = NUMBER.search(code)
    if match:
        old = match.group(1)
        new = str(int(old) + 1) if "." not in old else repr(float(old) + 1)
        return at(match, new, f"{old} -> {new}")
    match = re.search(r"\b(?:true|false)\b", code)
    if match:
        new = "false" if match.group() == "true" else "true"
        return at(match, new, f"{match.group()} -> {new}")
    match = re.search(r"\b(?:and|or)\b", code)
    if match:
        new = "or" if match.group() == "and" else "and"
        return at(match, new, f"{match.group()} -> {new}")
    return None


def mod_name(mod):
    try:
        with open(os.path.join(mod, "info.json"), encoding="utf-8") as handle:
            return json.load(handle).get("name")
    except (OSError, ValueError):
        return None


def lua_files(mod):
    result = []
    for root, dirs, files in os.walk(mod):
        dirs[:] = [d for d in dirs if d not in (".git", "node_modules")]
        for name in files:
            if name.endswith(".lua"):
                result.append(os.path.relpath(os.path.join(root, name), mod).replace(os.sep, "/"))
    return result


def require_graph(mod, files):
    """{file: set of mod files it requires}."""
    own = mod_name(mod)
    known = set(files)
    graph = {}
    for path in files:
        with open(os.path.join(mod, path), encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        targets = set()
        for name in REQUIRE.findall(text):
            prefix = re.match(r"^__([^/]+)__/", name)
            if prefix:
                if prefix.group(1) != own:
                    continue
                name = name[prefix.end():]
            if name.endswith(".lua"):
                name = name[:-4]
            base = name if "/" in name else name.replace(".", "/")
            here = os.path.dirname(path)
            for candidate in (base + ".lua", base + "/init.lua",
                              os.path.normpath(os.path.join(here, base + ".lua")).replace(os.sep, "/")):
                if candidate in known:
                    targets.add(candidate)
                    break
        graph[path] = targets
    return graph


def closure(graph, start):
    seen, stack = set(), [start]
    while stack:
        path = stack.pop()
        for target in graph.get(path, ()):
            if target not in seen:
                seen.add(target)
                stack.append(target)
    return seen


def test_env(mod):
    env = dict(os.environ)
    for key, value in env.items():
        prefix = "@" if value.startswith("@") else ""
        rest = value[len(prefix):]
        if rest.startswith("../"):
            env[key] = prefix + os.path.normpath(os.path.join(mod, rest))
    return env


def run_test(lua, copy, env, test, seconds):
    try:
        result = subprocess.run([lua, test], cwd=copy, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=max(1, seconds))
        return result.returncode == 0
    except subprocess.TimeoutExpired:
        return False


def compiles(lua, path):
    env = {key: value for key, value in os.environ.items() if key != "LUA_INIT"}
    env["MUTANT_FILE"] = path
    result = subprocess.run([lua, "-e", "assert(loadfile(os.getenv('MUTANT_FILE')))"], env=env,
                            stdin=subprocess.DEVNULL, capture_output=True)
    return result.returncode == 0


def main():
    parser = argparse.ArgumentParser(description="Report mutants of the changed Lua lines that the tests do not catch.")
    parser.add_argument("mod", nargs="?", default=".")
    parser.add_argument("--base")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--max-mutants", type=int, default=50)
    parser.add_argument("--max-seconds", type=float, default=300)
    args = parser.parse_args()
    mod = os.path.abspath(args.mod)
    level = "error" if args.strict else "warning"

    code, _ = git(mod, "rev-parse", "--is-inside-work-tree")
    if code != 0:
        print("mutants: not a git repository, skipped")
        return 0
    tests = sorted(os.path.relpath(path, mod).replace(os.sep, "/") for path in glob.glob(os.path.join(mod, TEST_GLOB)))
    if not tests:
        print(f"mutants: no {TEST_GLOB}, skipped")
        return 0
    base = base_ref(mod, args.base)
    if base is None:
        print("mutants: no base branch (--base, FACTORIO_MOD_CHECK_BASE, origin/$GITHUB_BASE_REF, origin/dev, origin/HEAD), skipped")
        return 0
    changes = added_lines(mod, base, checked)
    if changes is None:
        print(f"mutants: git diff against {base} failed, skipped")
        return 0

    lua = os.environ.get("LUA") or os.path.join(
        os.environ.get("FACTORIO_LUA_HOME", os.path.expanduser("~/.local/share/factorio-lua")), "5.2", "bin", "lua")
    if not os.access(lua, os.X_OK) and not shutil.which(lua):
        print(f"mutants: error: no Lua interpreter at {lua}, set LUA or run lua/setup.sh")
        return 1

    graph = require_graph(mod, lua_files(mod))
    covering = {test: closure(graph, test) for test in tests}
    plan, untested = [], []
    for path in sorted(changes):
        if not os.path.isfile(os.path.join(mod, path)):
            continue
        own_tests = [test for test in tests if path in covering[test]]
        with open(os.path.join(mod, path), encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        lines, codes = text.split("\n"), code_mask(text).split("\n")
        mutants = []
        for index, line in enumerate(lines):
            if changes[path] is not None and index + 1 not in changes[path]:
                continue
            mutant = mutate(line, codes[index])
            if mutant:
                mutants.append((index, mutant))
        if not mutants:
            continue
        if not own_tests:
            untested.append(path)
            continue
        plan.append((path, text, lines, own_tests, mutants))

    started = time.monotonic()
    killed = survived = invalid = tried = 0
    pending = sum(len(entry[4]) for entry in plan)
    env = test_env(mod)
    work = tempfile.mkdtemp(prefix="mutants-")
    try:
        copy = os.path.join(work, os.path.basename(mod))
        shutil.copytree(mod, copy, symlinks=True, ignore=shutil.ignore_patterns(".git", "node_modules"))
        green = {}
        for path, text, lines, own_tests, mutants in plan:
            for test in own_tests:
                if test not in green:
                    green[test] = run_test(lua, copy, env, test, TEST_SECONDS)
                    if not green[test]:
                        print(f"{test}: warning: test fails without mutants, left out")
            own_tests = [test for test in own_tests if green[test]]
            target = os.path.join(copy, path)
            for index, (new_line, description) in mutants:
                remaining = args.max_seconds - (time.monotonic() - started)
                if tried >= args.max_mutants or remaining <= 0:
                    break
                if not own_tests:
                    break
                pending -= 1
                mutated = lines[:index] + [new_line] + lines[index + 1:]
                with open(target, "w", encoding="utf-8") as handle:
                    handle.write("\n".join(mutated))
                try:
                    if not compiles(lua, target):
                        invalid += 1
                        continue
                    tried += 1
                    caught = False
                    for test in own_tests:
                        remaining = args.max_seconds - (time.monotonic() - started)
                        if not run_test(lua, copy, env, test, min(TEST_SECONDS, remaining)):
                            caught = True
                            break
                    if caught:
                        killed += 1
                    else:
                        survived += 1
                        names = ", ".join(own_tests[:3]) + (f" +{len(own_tests) - 3}" if len(own_tests) > 3 else "")
                        print(f"{path}:{index + 1}: {level}: mutant survived: {description} (tests: {names})")
                finally:
                    with open(target, "w", encoding="utf-8") as handle:
                        handle.write(text)
    finally:
        shutil.rmtree(work, ignore_errors=True)

    for path in untested:
        print(f"{path}: no test requires this module")
    print(f"mutants: against {base}, {tried} mutants, {killed} killed, {survived} survived, {invalid} invalid, "
          f"{pending} not checked, {len(untested)} modules without tests")
    return 1 if args.strict and survived else 0


if __name__ == "__main__":
    sys.exit(main())
