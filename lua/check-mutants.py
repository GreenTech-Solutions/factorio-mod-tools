#!/usr/bin/env python3
"""Mutate the changed lines of a mod's Lua modules and report a mutant that its tests do not catch.

A test that stays green when the code it covers is broken checks less than it seems to: it compares tables by
reference, takes the value the code sets as the value it started with, or checks a count with >= 1. Such a test is
found by breaking the code on purpose. This check makes up to three small changes (mutants) on each changed line
and runs the tests that load that module. A mutant all of them pass is a finding.

  lua/check-mutants.py [--python] [--base REF] [--strict] [--max-mutants 100] [--max-seconds 300] [mod directory]

Changed lines are the added lines of .lua files on top of the base (lua/git_diff.py: --base, else
$FACTORIO_MOD_CHECK_BASE, else the branch a pull request goes into, else origin/dev, else origin/HEAD), outside the
top-level tests/, test/ and spec/ folders. Up to three mutants per line, in this order:
  - delete a one-line assignment (the line becomes empty)
  - == and ~= swap
  - <= becomes <, >= becomes >, < becomes <=, > becomes >=
  - and and or swap
  - drop either operand in an unambiguous top-level chain of and/or
  - the first number + 1
  - true and false swap
  - delete a line that is only a function or method call (description: delete call "…")
  - drop unary not (description: drop not)
Comments, strings and lines that call log, error, assert or print are left alone. A mutant that does not compile is
counted as invalid, not as caught.

The tests of a module are the tests/lua/test_*.lua files that load it, directly or through other modules of the mod
(require("a.b") is a/b.lua or a/b/init.lua). Every test runs first without mutants: a test that fails then is left
out with a warning. The mutants run in a copy of the mod in a temporary folder, so the mod itself never changes. The
interpreter is $LUA, else Lua 5.2 of the check toolchain ($FACTORIO_LUA_HOME, default ~/.local/share/factorio-lua).
The tests run from the root of the copy with the caller's environment, as tests/run.sh runs them, so set LUA_INIT
and the like before the call. An environment value that starts with ../ or @../ is made absolute against the mod
folder, since the copy lives elsewhere. Each test run has 60 seconds, and a test that takes longer catches the mutant.

At most --max-mutants mutants (100 by default) and --max-seconds seconds per run, in file, line and mutation order.
The rest is reported as not checked. A surviving mutant prints file:line: warning: mutant survived: <mutant> (tests: …), with --strict error:
and exit 1. Without git, a base or tests/lua/test_*.lua the check is skipped with a note.

--python does the same for the Python tools of a repository: the changed lines of .py files (not test_*.py and not in
a tests/, test/ or spec/ folder) and the test_*.py files git knows. It uses up to three mutants per line from the same
list, with != for ~=, True and False, and a deleted assignment or call becomes pass. It also drops unary not. Lines
that print, log, error, raise, assert, import or test __name__ are left alone. A test covers the .py files of its project
(the folder above tests/, else its own folder) that it names,
directly or through files it names: import scan, spec_from_file_location(".../loops-diff.py") and a helpers.py that
imports the module all count. Each test runs as python3 -m unittest discover for that one file, from the top of its
package. The copy holds only the files git knows, so a pack folder with game mods next to its tools stays cheap.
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


def delimiters_balanced(code):
    pairs = {"(": ")", "[": "]", "{": "}"}
    stack = []
    for c in code:
        if c in "\0\1":
            continue
        if c in pairs:
            stack.append(pairs[c])
        elif c in ")]}":
            if not stack or stack.pop() != c:
                return False
    return not stack


def short(text, limit=60):
    text = text.strip()
    return text if len(text) <= limit else text[:limit - 1] + "…"


def expression_span(code, python=False):
    """The bounds of a single-line condition or expression, or None when its bounds are unclear."""
    visible = code.replace(COMMENT_FILL, " ")
    prefix = re.match(r"^\s*(?:if|elif|elseif|while|until)\b\s*", visible)

    def top_level_tokens(pattern, start=0, end=None):
        end = len(visible) if end is None else end
        matches = []
        stack = []
        pairs = {"(": ")", "[": "]", "{": "}"}
        i = start
        while i < end:
            c = visible[i]
            if c in "\0\1":
                i += 1
                continue
            if c in pairs:
                stack.append(pairs[c])
                i += 1
                continue
            if c in ")]}":
                if not stack or stack.pop() != c:
                    return None
                i += 1
                continue
            match = pattern.match(visible, i, end)
            if match:
                matches.append((match.group(), match.start(), match.end(), len(stack)))
                i = match.end()
                continue
            i += 1
        if stack:
            return None
        return matches

    if prefix:
        start = prefix.end()
        if not python and prefix.group().strip() == "until":
            end = len(visible)
        else:
            stop_word = r"\b(?:then|do)\b" if not python else r":"
            stops = top_level_tokens(re.compile(stop_word), start)
            if stops is None or not stops:
                return None
            stops = [token for token in stops if token[3] == 0]
            if not stops:
                return None
            end = stops[0][1]
        while start < end and visible[start].isspace():
            start += 1
        while end > start and visible[end - 1].isspace():
            end -= 1
        return (start, end) if start < end else None

    returned = re.match(r"^\s*return\b\s*", visible)
    if returned:
        start = returned.end()
    else:
        start = 0

    # A plain assignment's right hand side is an expression too. Comparisons and
    # augmented assignments are not assignment boundaries here.
    assignments = top_level_tokens(re.compile(r"(?<![<>=!~:+*/%\-])=(?!=)"), start)
    if assignments is None:
        return None
    assignments = [token for token in assignments if token[3] == 0]
    if assignments:
        start = assignments[0][2]

    end = len(visible)
    if not python:
        if re.search(r"\bfunction\b", visible[start:]):
            return None
        terminator = r";|\bend\b"
    else:
        terminator = r";"
    stops = top_level_tokens(re.compile(terminator), start)
    if stops is None:
        return None
    stops = [token for token in stops if token[3] == 0]
    if stops:
        end = stops[0][1]
    while start < end and visible[start].isspace():
        start += 1
    while end > start and (visible[end - 1].isspace() or visible[end - 1] == "\0"):
        end -= 1
    return (start, end) if start < end else None


def logical_drop_mutants(line, code, python=False):
    """Drop a logical operand only when the expression boundary is unambiguous."""
    span = expression_span(code, python)
    if not span:
        return []
    start, end = span
    visible = code.replace(COMMENT_FILL, " ")
    operators = []
    pairs = {"(": ")", "[": "]", "{": "}"}
    nesting = []
    top_level_comma = False
    i = start
    while i < end:
        c = visible[i]
        if c in "\0\1":
            i += 1
            continue
        if c in pairs:
            nesting.append(pairs[c])
            i += 1
            continue
        if c in ")]}":
            if not nesting or nesting.pop() != c:
                return []
            i += 1
            continue
        if c == "," and not nesting:
            top_level_comma = True
        match = re.match(r"\b(?:and|or)\b", visible[i:end])
        if match:
            op_end = i + match.end()
            operators.append((match.group(), i, op_end, len(nesting)))
            i = op_end
            continue
        i += 1
    if nesting or top_level_comma or not operators or any(op[3] for op in operators):
        return []
    # `and` and `or` have different precedence. A mixed expression is safe to
    # leave alone; same-operator chains have clear term boundaries.
    if len({op[0] for op in operators}) != 1:
        return []

    terms, cursor = [], start
    for _, op_start, op_end, _ in operators:
        term_start, term_end = cursor, op_start
        while term_start < term_end and visible[term_start].isspace():
            term_start += 1
        while term_end > term_start and visible[term_end - 1].isspace():
            term_end -= 1
        if term_start == term_end:
            return []
        terms.append((term_start, term_end))
        cursor = op_end
    term_start, term_end = cursor, end
    while term_start < term_end and visible[term_start].isspace():
        term_start += 1
    while term_end > term_start and visible[term_end - 1].isspace():
        term_end -= 1
    if term_start == term_end:
        return []
    terms.append((term_start, term_end))

    result = []

    def rewritten(kept_terms, kept_operators):
        expression = line[kept_terms[0][0]:kept_terms[0][1]]
        for index, operator_index in enumerate(kept_operators):
            _, op_start, op_end, _ = operators[operator_index]
            expression += " " + line[op_start:op_end] + " " + line[kept_terms[index + 1][0]:kept_terms[index + 1][1]]
        return line[:start] + expression + line[end:]

    for index, (_, op_start, op_end, _) in enumerate(operators):
        right_end = terms[index + 1][1]
        kept_terms = terms[:index + 1] + terms[index + 2:]
        kept_operators = list(range(len(operators)))
        kept_operators.pop(index)
        result.append((rewritten(kept_terms, kept_operators), f'drop "{short(line[op_start:right_end])}"'))
        left_start = terms[index][0]
        kept_terms = terms[:index] + terms[index + 1:]
        kept_operators = list(range(len(operators)))
        kept_operators.pop(index)
        result.append((rewritten(kept_terms, kept_operators), f'drop "{short(line[left_start:op_end])}"'))
    return result


CALL_IDENT = r"[A-Za-z_]\w*"
CALL_BASE = rf"(?:{CALL_IDENT}|require\s*\([^()]*\))"
CALL_PATH = re.compile(rf"{CALL_BASE}(?:\s*(?:\.\s*{CALL_IDENT}|:\s*{CALL_IDENT}|\[[^\]\n]*\]))*")


def call_statement(code, python=False):
    """Whether the visible line consists only of a complete named function/method call."""
    bare = code.replace(COMMENT_FILL, " ").strip()
    if not python:
        bare = bare[:-1].rstrip() if bare.endswith(";") else bare
    if not bare.endswith(")") or not delimiters_balanced(bare):
        return False
    depth = 0
    opening = None
    for i in range(len(bare) - 1, -1, -1):
        if bare[i] == ")":
            depth += 1
        elif bare[i] == "(":
            depth -= 1
            if depth == 0:
                opening = i
                break
            if depth < 0:
                return False
    return opening is not None and CALL_PATH.fullmatch(bare[:opening].rstrip()) is not None


def unique_mutants(candidates):
    result, seen = [], set()
    for mutant in candidates:
        if mutant[0] not in seen:
            seen.add(mutant[0])
            result.append(mutant)
        if len(result) == 3:
            break
    return result


def mutate(line, code):
    """Return up to three distinct (mutated line, description) pairs for a Lua line."""
    bare = code.replace(COMMENT_FILL, "").strip()
    if not bare or SKIP_CALL.search(code):
        return []
    candidates = []

    if ASSIGNMENT.match(code) and balanced(code) and not OPEN_END.search(code.rstrip(COMMENT_FILL + " \t")):
        candidates.append(("", f'delete "{short(line)}"'))

    def at(match, new, description):
        return line[:match.start()] + new + line[match.end():], description

    match = re.search(r"==|~=", code)
    if match:
        new = "~=" if match.group() == "==" else "=="
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    match = re.search(r"<=|>=|<|>", code)
    if match:
        new = {"<=": "<", ">=": ">", "<": "<=", ">": ">="}[match.group()]
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    match = re.search(r"\b(?:and|or)\b", code)
    if match:
        new = "or" if match.group() == "and" else "and"
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    candidates.extend(logical_drop_mutants(line, code))
    match = NUMBER.search(code)
    if match:
        old = match.group(1)
        new = str(int(old) + 1) if "." not in old else repr(float(old) + 1)
        candidates.append(at(match, new, f"{old} -> {new}"))
    match = re.search(r"\b(?:true|false)\b", code)
    if match:
        new = "false" if match.group() == "true" else "true"
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    if call_statement(code):
        candidates.append(("", f'delete call "{short(line)}"'))
    for match in re.finditer(r"\bnot\b", code):
        operand = code[match.end():].replace(COMMENT_FILL, " ").strip()
        if not operand or re.match(r"^(?:then|do|else|elseif|end|and|or)\b", operand):
            continue
        candidates.append((line[:match.start()] + line[match.end():], "drop not"))
    return unique_mutants(candidates)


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


PY_SKIP_PARTS = {"tests", "test", "spec", "node_modules", ".git", "__pycache__"}
PY_ASSIGNMENT = re.compile(r"^\s*" + TARGET + r"(?:\s*,\s*" + TARGET + r")*\s*(?::[^=]+)?=(?!=)")
PY_KEYWORD_START = re.compile(r"^\s*(?:if|elif|else|for|while|with|def|class|return|try|except|finally|yield|async|await|"
                              r"lambda|match|case)\b")
PY_SKIP = re.compile(r"\b(?:print|raise|assert|import|del|global|nonlocal)\b|\b(?:log|error)\s*\(|"
                     r"\blog(?:ger|ging)?\.|__name__|^\s*@")
PY_OPEN_END = re.compile(r"(?:[,(\[{=+\-*/%<>|&\\:.]|\b(?:and|or|not|in|is|lambda|else))\s*$")
PY_COMPARE = re.compile(r"<=|>=|(?<![<>\-])[<>](?![<>=])")


def py_checked(path):
    parts = path.split("/")
    name = parts[-1]
    return (path.endswith(".py") and not name.startswith("test_") and name != "conftest.py"
            and not set(parts[:-1]) & PY_SKIP_PARTS)


def py_mask(text):
    """Python source with comments replaced by COMMENT_FILL and strings by STRING_FILL, newlines kept."""
    out, i, n = [], 0, len(text)
    while i < n:
        c = text[i]
        if c == "#":
            end = text.find("\n", i)
            end = n if end < 0 else end
            out.append(COMMENT_FILL * (end - i))
            i = end
        elif c in "\"'":
            quote = c * 3 if text.startswith(c * 3, i) else c
            j = i + len(quote)
            while j < n and not text.startswith(quote, j) and (len(quote) == 3 or text[j] != "\n"):
                j += 2 if text[j] == "\\" else 1
            j = min(j + len(quote), n)
            out.append(re.sub(r"[^\n]", STRING_FILL, text[i:j]))
            i = j
        else:
            out.append(c)
            i += 1
    return "".join(out)


def py_mutate(line, code):
    """Return up to three distinct (mutated line, description) pairs for a Python line."""
    bare = code.replace(COMMENT_FILL, "").replace(STRING_FILL, "").strip()
    if not bare or PY_SKIP.search(code):
        return []
    candidates = []
    if (not PY_KEYWORD_START.match(code) and PY_ASSIGNMENT.match(code) and balanced(code)
            and not PY_OPEN_END.search(code.rstrip(COMMENT_FILL + " \t"))):
        candidates.append((re.match(r"\s*", line).group() + "pass", f'delete "{short(line)}"'))

    def at(match, new, description):
        return line[:match.start()] + new + line[match.end():], description

    match = re.search(r"==|!=", code)
    if match:
        new = "!=" if match.group() == "==" else "=="
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    match = PY_COMPARE.search(code)
    if match:
        new = {"<=": "<", ">=": ">", "<": "<=", ">": ">="}[match.group()]
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    match = re.search(r"\b(?:and|or)\b", code)
    if match:
        new = "or" if match.group() == "and" else "and"
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    candidates.extend(logical_drop_mutants(line, code, python=True))
    match = NUMBER.search(code)
    if match:
        old = match.group(1)
        new = str(int(old) + 1) if "." not in old else repr(float(old) + 1)
        candidates.append(at(match, new, f"{old} -> {new}"))
    match = re.search(r"\b(?:True|False)\b", code)
    if match:
        new = "False" if match.group() == "True" else "True"
        candidates.append(at(match, new, f"{match.group()} -> {new}"))
    if call_statement(code, python=True):
        candidates.append((re.match(r"\s*", line).group() + "pass", f'delete call "{short(line)}"'))
    for match in re.finditer(r"\bnot\b", code):
        before = code[:match.start()]
        after = code[match.end():]
        # `is not` and `not in` are two-token comparison operators, not unary not.
        if re.search(r"\bis\s+$", before) or re.match(r"\s+in\b", after):
            continue
        operand = after.replace(COMMENT_FILL, " ").strip()
        if not operand or re.match(r"^(?:else|elif|and|or)\b|^:", operand):
            continue
        candidates.append((line[:match.start()] + line[match.end():], "drop not"))
    return unique_mutants(candidates)


def listed_files(mod):
    """Files git knows in the folder: tracked ones, and untracked ones that are not ignored."""
    _, out = git(mod, "ls-files", "-co", "--exclude-standard", "--", ".")
    return sorted(set(out.splitlines()))


def py_project(test):
    folder = os.path.dirname(test)
    return os.path.dirname(folder) if os.path.basename(folder) in ("tests", "test") else folder


def py_covering(mod, tests, files):
    """{test: the .py files of its project that it names, directly or through other files it names}."""
    texts = {}

    def text_of(path):
        if path not in texts:
            with open(os.path.join(mod, path), encoding="utf-8", errors="replace") as handle:
                texts[path] = handle.read()
        return texts[path]

    result = {}
    python = [path for path in files if path.endswith(".py") and os.path.isfile(os.path.join(mod, path))]
    for test in tests:
        project = py_project(test)
        local = [path for path in python if project == "" or path.startswith(project + "/")]
        stems = {path: re.compile(r"(?<![\w-])" + re.escape(os.path.basename(path)[:-3]) + r"(?![\w-])")
                 for path in local}
        seen, stack = set(), [test]
        while stack:
            text = text_of(stack.pop())
            for path, stem in stems.items():
                if path not in seen and path != test and stem.search(text):
                    seen.add(path)
                    stack.append(path)
        result[test] = seen
    return result


def run_py_test(copy, env, test, seconds):
    folder = os.path.dirname(test) or "."
    top = folder
    while top != "." and os.path.isfile(os.path.join(copy, top, "__init__.py")):
        top = os.path.dirname(top) or "."
    try:
        result = subprocess.run([sys.executable, "-m", "unittest", "discover", "-s", folder, "-t", top, "-p",
                                 os.path.basename(test)], cwd=copy, env=env, stdin=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=max(1, seconds))
        return result.returncode == 0
    except subprocess.TimeoutExpired:
        return False


def py_compiles(path):
    try:
        with open(path, encoding="utf-8") as handle:
            compile(handle.read(), path, "exec")
        return True
    except (SyntaxError, ValueError):
        return False


def copy_listed(mod, copy, files):
    for path in files:
        source, target = os.path.join(mod, path), os.path.join(copy, path)
        if not os.path.lexists(source):
            continue
        os.makedirs(os.path.dirname(target), exist_ok=True)
        if os.path.islink(source):
            os.symlink(os.readlink(source), target)
        elif os.path.isfile(source):
            shutil.copy2(source, target)


def main():
    parser = argparse.ArgumentParser(description="Report mutants of the changed lines that the tests do not catch.")
    parser.add_argument("mod", nargs="?", default=".")
    parser.add_argument("--python", action="store_true", help="Python modules and their test_*.py instead of Lua")
    parser.add_argument("--base")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--max-mutants", type=int, default=100)
    parser.add_argument("--max-seconds", type=float, default=300)
    args = parser.parse_args()
    mod = os.path.abspath(args.mod)
    level = "error" if args.strict else "warning"

    code, _ = git(mod, "rev-parse", "--is-inside-work-tree")
    if code != 0:
        print("mutants: not a git repository, skipped")
        return 0
    if args.python:
        files = listed_files(mod)
        tests = [path for path in files if os.path.basename(path).startswith("test_") and path.endswith(".py")
                 and os.path.isfile(os.path.join(mod, path))]
        pattern = "test_*.py"
    else:
        tests = sorted(os.path.relpath(path, mod).replace(os.sep, "/") for path in glob.glob(os.path.join(mod, TEST_GLOB)))
        pattern = TEST_GLOB
    if not tests:
        print(f"mutants: no {pattern}, skipped")
        return 0
    base = base_ref(mod, args.base)
    if base is None:
        print("mutants: no base branch (--base, FACTORIO_MOD_CHECK_BASE, origin/$GITHUB_BASE_REF, origin/dev, origin/HEAD), skipped")
        return 0
    changes = added_lines(mod, base, py_checked if args.python else checked)
    if changes is None:
        print(f"mutants: git diff against {base} failed, skipped")
        return 0

    lua = os.environ.get("LUA") or os.path.join(
        os.environ.get("FACTORIO_LUA_HOME", os.path.expanduser("~/.local/share/factorio-lua")), "5.2", "bin", "lua")
    if args.python:
        covering = py_covering(mod, tests, files)
        mask, mutate_line = py_mask, py_mutate

        def run(copy, env, test, seconds):
            return run_py_test(copy, env, test, seconds)

        def valid(path):
            return py_compiles(path)
    else:
        if not os.access(lua, os.X_OK) and not shutil.which(lua):
            print(f"mutants: error: no Lua interpreter at {lua}, set LUA or run lua/setup.sh")
            return 1
        graph = require_graph(mod, lua_files(mod))
        covering = {test: closure(graph, test) for test in tests}
        mask, mutate_line = code_mask, mutate

        def run(copy, env, test, seconds):
            return run_test(lua, copy, env, test, seconds)

        def valid(path):
            return compiles(lua, path)
    plan, untested = [], []
    for path in sorted(changes):
        if not os.path.isfile(os.path.join(mod, path)):
            continue
        own_tests = [test for test in tests if path in covering[test]]
        with open(os.path.join(mod, path), encoding="utf-8", errors="replace") as handle:
            text = handle.read()
        lines, codes = text.split("\n"), mask(text).split("\n")
        mutants = []
        for index, line in enumerate(lines):
            if changes[path] is not None and index + 1 not in changes[path]:
                continue
            line_mutants = mutate_line(line, codes[index])
            mutants.extend((index, mutant) for mutant in line_mutants)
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
    env["PYTHONDONTWRITEBYTECODE"] = "1"
    work = tempfile.mkdtemp(prefix="mutants-")
    try:
        copy = os.path.join(work, os.path.basename(mod))
        if args.python:
            copy_listed(mod, copy, files)
        else:
            shutil.copytree(mod, copy, symlinks=True, ignore=shutil.ignore_patterns(".git", "node_modules"))
        green = {}
        for path, text, lines, own_tests, mutants in plan:
            for test in own_tests:
                if test not in green:
                    green[test] = run(copy, env, test, TEST_SECONDS)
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
                    if not valid(target):
                        invalid += 1
                        continue
                    tried += 1
                    caught = False
                    for test in own_tests:
                        remaining = args.max_seconds - (time.monotonic() - started)
                        if not run(copy, env, test, min(TEST_SECONDS, remaining)):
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
